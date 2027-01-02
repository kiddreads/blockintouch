//! Publishes one Bonjour service through the system's DNS-SD library (in libSystem on Apple
//! platforms). On iOS the host app's Info.plist must list the type under NSBonjourServices, and
//! iOS asks the user for Local Network access.

#[cfg(target_vendor = "apple")]
mod imp {
    use std::ffi::{c_char, c_int, c_void, CString};
    use std::os::fd::{AsRawFd, RawFd};

    use tokio::io::unix::AsyncFd;

    type ServiceRef = *mut c_void;
    type RegisterReply = extern "C" fn(
        ServiceRef,
        u32,
        i32,
        *const c_char,
        *const c_char,
        *const c_char,
        *mut c_void,
    );

    extern "C" {
        fn DNSServiceRegister(
            service: *mut ServiceRef,
            flags: u32,
            interface: u32,
            name: *const c_char,
            regtype: *const c_char,
            domain: *const c_char,
            host: *const c_char,
            port: u16,
            txt_len: u16,
            txt: *const c_void,
            callback: Option<RegisterReply>,
            context: *mut c_void,
        ) -> i32;
        fn DNSServiceRefSockFD(service: ServiceRef) -> c_int;
        fn DNSServiceProcessResult(service: ServiceRef) -> i32;
        fn DNSServiceRefDeallocate(service: ServiceRef);
    }

    /// kDNSServiceErr_PolicyDenied
    const POLICY_DENIED: i32 = -65570;

    struct Fd(RawFd);
    impl AsRawFd for Fd {
        fn as_raw_fd(&self) -> RawFd {
            self.0
        }
    }

    struct Service(ServiceRef);
    impl Drop for Service {
        fn drop(&mut self) {
            // SAFETY: from a successful DNSServiceRegister, released once. This also closes the
            // socket and withdraws the announcement.
            unsafe { DNSServiceRefDeallocate(self.0) }
        }
    }

    extern "C" fn replied(
        _: ServiceRef,
        _: u32,
        error: i32,
        _: *const c_char,
        _: *const c_char,
        _: *const c_char,
        context: *mut c_void,
    ) {
        // SAFETY: `context` is the boxed error code of the Advertisement being processed.
        unsafe { *(context as *mut i32) = error };
    }

    pub struct Advertisement {
        // dropped in this order: stop watching the socket, then release the service
        socket: AsyncFd<Fd>,
        service: Service,
        error: Box<i32>,
    }

    // SAFETY: the service reference is only used by the one pairing thread that owns this.
    unsafe impl Send for Advertisement {}

    impl Advertisement {
        pub fn start(instance: &str, service_type: &str, port: u16, txt: &[(String, String)]) -> Result<Self, String> {
            let record = super::txt_record(txt);
            let name = CString::new(instance).map_err(|_| "Bad service name".to_string())?;
            let regtype = CString::new(service_type).map_err(|_| "Bad service type".to_string())?;
            let mut error = Box::new(0i32);
            let mut service: ServiceRef = std::ptr::null_mut();
            // SAFETY: the strings and the record live through the call; `error` is boxed and lives
            // as long as the service.
            let status = unsafe {
                DNSServiceRegister(
                    &mut service,
                    0,
                    0,
                    name.as_ptr(),
                    regtype.as_ptr(),
                    std::ptr::null(),
                    std::ptr::null(),
                    port.to_be(),
                    record.len() as u16,
                    record.as_ptr().cast(),
                    Some(replied),
                    (&mut *error as *mut i32).cast(),
                )
            };
            if status != 0 {
                return Err(super::refused(status, status == POLICY_DENIED));
            }
            let service = Service(service);
            // SAFETY: a live service reference. The socket is the service's: `socket` is declared
            // before `service`, so it stops being watched before the service closes it.
            #[allow(deprecated)] // the replacement isn't in every tokio 1.x this builds with
            let socket = AsyncFd::new(Fd(unsafe { DNSServiceRefSockFD(service.0) }))
                .map_err(|e| format!("Couldn't announce: {e}"))?;
            Ok(Self { socket, service, error })
        }

        /// Never returns while the announcement is fine. `Ok` is a refusal worth trying again,
        /// `Err` one that isn't.
        pub async fn problem(this: Option<&mut Self>) -> Result<String, String> {
            let Some(this) = this else { return std::future::pending().await };
            loop {
                let mut ready = match this.socket.readable().await {
                    Ok(ready) => ready,
                    Err(e) => return Err(format!("Couldn't announce: {e}")),
                };
                // SAFETY: a live service with a reply waiting.
                let status = unsafe { DNSServiceProcessResult(this.service.0) };
                ready.clear_ready();
                let code = if status != 0 { status } else { *this.error };
                if code == POLICY_DENIED {
                    return Ok(super::refused(code, true));
                }
                if code != 0 {
                    return Err(super::refused(code, false));
                }
            }
        }
    }
}

#[cfg(not(target_vendor = "apple"))]
mod imp {
    pub struct Advertisement;

    impl Advertisement {
        pub fn start(_: &str, _: &str, _: u16, _: &[(String, String)]) -> Result<Self, String> {
            Err("Announcing is only built for Apple systems; set \"advertise\" to false.".into())
        }

        pub async fn problem(_: Option<&mut Self>) -> Result<String, String> {
            std::future::pending().await
        }
    }
}

pub use imp::Advertisement;

#[cfg_attr(not(target_vendor = "apple"), allow(dead_code))]
fn refused(code: i32, local_network: bool) -> String {
    if local_network {
        "Allow Local Network access for this app (Settings > Privacy & Security > Local Network).".into()
    } else {
        format!("iOS refused to announce the pairing (error {code}).")
    }
}

/// DNS-SD TXT record: each entry is a length byte and "key=value".
#[cfg_attr(not(target_vendor = "apple"), allow(dead_code))]
fn txt_record(entries: &[(String, String)]) -> Vec<u8> {
    let mut record = Vec::new();
    for (key, value) in entries {
        let entry = format!("{key}={value}");
        let bytes = &entry.as_bytes()[..entry.len().min(255)];
        record.push(bytes.len() as u8);
        record.extend_from_slice(bytes);
    }
    record
}

#[cfg(test)]
mod tests {
    #[test]
    fn txt_entries_are_length_prefixed() {
        let record = super::txt_record(&[("ver".into(), "26".into()), ("a".into(), "".into())]);
        assert_eq!(record, b"\x06ver=26\x02a=");
    }
}
