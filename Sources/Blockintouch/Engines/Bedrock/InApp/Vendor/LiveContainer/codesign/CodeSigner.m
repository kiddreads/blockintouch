// Vendored from LiveContainer (AGPL-3.0, LiveContainerSwiftUI/codesign/CodeSigner.m), modified for
// Blockintouch where marked: the SecuritySigner/LCCertWrapper classes are replaced by BTCodeSigner.
//
//  CodeSigner.m
//  codesign
//
//  Created by samsam on 1/15/26.
//

#import "CodeSigner.h"
#import <Security/Security.h>
#import "SecCodeSigner.h"
#import "SecStaticCode.h"
#import "../LCMachOUtils.h"
#import <libkern/OSByteOrder.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <errno.h>
#import <stdio.h>
#import "AppleCerts.h"

CFArrayRef SecCertificateCopyOrganizationalUnit(SecCertificateRef certificate);
CFAbsoluteTime SecCertificateNotValidAfter(SecCertificateRef certificate);

static NSError *securityError(OSStatus status, NSString *operation) {
    NSString *message = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
    NSString *description = [NSString stringWithFormat:@"%@ (%@)", operation, message ?: @(status)];
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: description}];
}

static bool appleG3Installed = false;
static void installAppleDevelopmentIntermediate(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id intermediate;
        
        CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, Apple_Worldwide_Developer_Relations_Certification_Authority_G3, sizeof(Apple_Worldwide_Developer_Relations_Certification_Authority_G3), kCFAllocatorNull);

        intermediate = CFBridgingRelease(SecCertificateCreateWithData(NULL, data));
        CFRetain(data);
        if (intermediate) {
            NSDictionary *query = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassCertificate,
                (__bridge id)kSecValueRef: intermediate
            };
            OSStatus status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
            if (status != errSecSuccess && status != errSecDuplicateItem) {
                NSLog(@"[LC] %@", securityError(status, @"Could not import the Apple development intermediate"));
            }
        }
        appleG3Installed = true;
    });
}

static BOOL isMachOExecutable(NSURL *url) {
    FILE *file = fopen(url.fileSystemRepresentation, "rb");
    if (!file) return NO;
    
    struct mach_header_64 header;
    size_t len = fread(&header, 1, sizeof(header), file);
    fclose(file);
    
    if (len >= sizeof(uint32_t) && header.magic == FAT_CIGAM) {
        return true;
    }
    // thin 64-bit Mach-O for the CPU only: GPU binaries such as Metal archives (cputype applegpu, 0x01000013) are data, not code, and have no room for a code signature
    return len == sizeof(header) && header.magic == MH_MAGIC_64 && header.cputype == CPU_TYPE_ARM64;

}

static NSArray<NSURL *> *nestedMachOFiles(NSURL *bundleURL, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    __block NSError *enumerationError;
    NSDirectoryEnumerator<NSURL *> *enumerator = [fm enumeratorAtURL:bundleURL
                                        includingPropertiesForKeys:@[NSURLIsRegularFileKey]
                                                           options:NSDirectoryEnumerationSkipsHiddenFiles
                                                      errorHandler:^BOOL(__unused NSURL *url, NSError *directoryError) {
        enumerationError = directoryError;
        return NO;
    }];
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSURL *url in enumerator) {
        NSNumber *isRegularFile;
        if (![url getResourceValue:&isRegularFile forKey:NSURLIsRegularFileKey error:error]) return nil;
        if (isRegularFile.boolValue && isMachOExecutable(url)) [files addObject:url];
    }
    if (enumerationError) {
        *error = enumerationError;
        return nil;
    }

    [files sortUsingComparator:^NSComparisonResult(NSURL *left, NSURL *right) {
        NSComparisonResult depthOrder = [@(right.pathComponents.count) compare:@(left.pathComponents.count)];
        return depthOrder == NSOrderedSame ? [left.path compare:right.path] : depthOrder;
    }];
    return files;
}

static NSError *applySignature(NSURL *url, NSDictionary *parameters) {
    SecCodeSignerRef signer = NULL;
    OSStatus status = SecCodeSignerCreate((__bridge CFDictionaryRef)parameters, kSecCSDefaultFlags, &signer);
    if (status != errSecSuccess) return securityError(status, @"Could not create the code signer");

    SecStaticCodeRef code = NULL;
    status = SecStaticCodeCreateWithPathAndAttributes((__bridge CFURLRef)url, kSecCSDefaultFlags, (__bridge CFDictionaryRef)@{}, &code);
    if (status != errSecSuccess) {
        CFRelease(signer);
        return securityError(status, @"Could not open the executable for signing");
    }

    CFErrorRef signingError = NULL;
    status = SecCodeSignerAddSignatureWithErrors(signer, code, kSecCSDefaultFlags, &signingError);
    if(status == errSecInternalComponent && !appleG3Installed) {
        installAppleDevelopmentIntermediate();
        signingError = NULL;
        status = SecCodeSignerAddSignatureWithErrors(signer, code, kSecCSDefaultFlags, &signingError);
    }
    NSError *error = CFBridgingRelease(signingError);
    CFRelease(code);
    CFRelease(signer);
    return status == errSecSuccess ? nil : (error ?: securityError(status, @"Could not sign the executable"));
}

static NSError *signFile(NSURL *url, NSDictionary *parameters) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *directory = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:
                        [@".lc-sign-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSError *error;
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:nil error:&error]) return error;

    // Replace the original with a newly signed inode so the kernel discards its cached signature.
    NSURL *copy = [directory URLByAppendingPathComponent:url.lastPathComponent isDirectory:NO];
    if ([fm copyItemAtURL:url toURL:copy error:&error]) {
        error = applySignature(copy, parameters);
        if (!error && rename(copy.fileSystemRepresentation, url.fileSystemRepresentation) != 0) {
            error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
    }
    [fm removeItemAtURL:directory error:nil];
    return error;
}

static void fixMachO(NSURL *file) {
    LCParseMachO(file.fileSystemRepresentation, NO, ^(const char *path, struct mach_header_64 *header, int fd, void *filePtr, uint64_t sliceSize) {
        
        struct load_command *command;
        if(header->magic == MH_MAGIC) {
            command = (struct load_command *)((uint8_t*)header + sizeof(struct mach_header));
        } else {
            command = (struct load_command *)((uint8_t*)header + sizeof(struct mach_header_64));
        }
        
        for(int i = 0; i < header->ncmds; i++) {
            if (command->cmd == LC_CODE_SIGNATURE) {
                // fix #1794, malformed mach-o file, LC_CODE_SIGNATURE does not point to end of file
                // https://github.com/apple-oss-distributions/Security/blob/db15acbe6a7f257a859ad9a3bb86097bfe0679d9/OSX/include/security_codesigning/codesign_alloc.cpp#L244
                struct linkedit_data_command* csCmd = (struct linkedit_data_command* )command;
                if(csCmd->dataoff + csCmd->datasize < sliceSize - 7 || csCmd->dataoff + csCmd->datasize > sliceSize) {
                    csCmd->datasize = (uint32_t)sliceSize - csCmd->dataoff;
                }
                
            }
            
            command = (struct load_command *)((void *)command + command->cmdsize);
        }
    });
}

// Blockintouch change: signs with an identity read by the caller, and returns the failures.
static NSError *signFiles(NSArray<NSURL *> *files, SecIdentityRef identity, NSString *identifier) {
    NSDictionary *parameters = @{
        (__bridge id)kSecCodeSignerIdentity: (__bridge id)identity,
        (__bridge id)kSecCodeSignerIdentifier: identifier
    };
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSURL *url in files) {
        @autoreleasepool {
            fixMachO(url);
            NSError *fileError = signFile(url, parameters);
            if (fileError) {
                [failures addObject:[NSString stringWithFormat:@"%@: %@", url.lastPathComponent, fileError.localizedDescription]];
            }
        }
    }
    if (failures.count) {
        return [NSError errorWithDomain:NSOSStatusErrorDomain code:errSecCSUnsigned
                               userInfo:@{NSLocalizedDescriptionKey: [failures componentsJoinedByString:@"\n"]}];
    }
    return nil;
}

@implementation BTCodeSigner

+ (BOOL)signBundleAtURL:(NSURL *)bundleURL identity:(SecIdentityRef)identity identifier:(NSString *)identifier error:(NSError **)error {
    NSError *failure;
    NSArray<NSURL *> *files = nestedMachOFiles(bundleURL, &failure);
    if (!files.count) {
        if (error) *error = failure ?: securityError(errSecCSNoMainExecutable, @"No Mach-O executables found");
        return NO;
    }
    failure = signFiles(files, identity, identifier);
    if (failure && error) *error = failure;
    return failure == nil;
}

+ (BOOL)signFileAtURL:(NSURL *)fileURL identity:(SecIdentityRef)identity identifier:(NSString *)identifier error:(NSError **)error {
    NSError *failure = signFiles(@[fileURL], identity, identifier);
    if (failure && error) *error = failure;
    return failure == nil;
}

+ (nullable NSString *)teamOfIdentity:(SecIdentityRef)identity {
    SecCertificateRef certificate = NULL;
    if (SecIdentityCopyCertificate(identity, &certificate) != errSecSuccess || !certificate) return nil;
    NSArray *units = CFBridgingRelease(SecCertificateCopyOrganizationalUnit(certificate));
    CFRelease(certificate);
    return [units.firstObject isKindOfClass:NSString.class] ? units.firstObject : nil;
}

+ (nullable NSDate *)expiryOfIdentity:(SecIdentityRef)identity {
    SecCertificateRef certificate = NULL;
    if (SecIdentityCopyCertificate(identity, &certificate) != errSecSuccess || !certificate) return nil;
    NSDate *date = [NSDate dateWithTimeIntervalSinceReferenceDate:SecCertificateNotValidAfter(certificate)];
    CFRelease(certificate);
    return date;
}

@end
