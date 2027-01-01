#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdlib.h>
#include <stdio.h>

// In-process test host only. No keychain or device access.
static inline CFDataRef DFSign(CFDataRef packet) {
    const char *name = getenv("DF_TEST_KEY");
    if (!name || !packet) return NULL;
    FILE *f = fopen(name, "rb");
    if (!f) return NULL;
    UInt8 bytes[97];
    size_t count = fread(bytes, 1, sizeof bytes, f);
    fclose(f);
    if (count != sizeof bytes) return NULL;
    CFDataRef data = CFDataCreate(NULL, bytes, count);
    const void *names[] = { kSecAttrKeyType, kSecAttrKeyClass };
    const void *values[] = { kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPrivate };
    CFDictionaryRef cfg = CFDictionaryCreate(NULL, names, values, 2, NULL, NULL);
    SecKeyRef key = SecKeyCreateWithData(data, cfg, NULL);
    CFRelease(data);
    CFRelease(cfg);
    if (!key) return NULL;
    CFDataRef signature = SecKeyCreateSignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, packet, NULL);
    CFRelease(key);
    if (!signature) return NULL;
    CFMutableDataRef result = CFDataCreateMutableCopy(NULL, 0, packet);
    CFDataAppendBytes(result, CFDataGetBytePtr(signature), CFDataGetLength(signature));
    CFRelease(signature);
    return result;
}
