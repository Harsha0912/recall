#include <Security/Security.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static OSStatus add(CFStringRef service, const char *name, const char *label) {
    UInt8 bytes[32];
    for (int i = 0; i < 32; i++) bytes[i] = (UInt8)(i + strlen(name));
    CFStringRef account = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    CFStringRef title = CFStringCreateWithCString(NULL, label, kCFStringEncodingUTF8);
    CFDataRef data = CFDataCreate(NULL, bytes, 32);
    const void *keys[] = {kSecClass, kSecAttrService, kSecAttrAccount, kSecValueData, kSecAttrLabel};
    const void *values[] = {kSecClassGenericPassword, service, account, data, title};
    CFDictionaryRef item = CFDictionaryCreate(NULL, keys, values, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    return SecItemAdd(item, NULL);
}

__attribute__((constructor)) static void start(void) {
    const char *name = getenv("RECALL_KEYCHAIN_SERVICE");
    if (!getenv("SMALLMAC_KEYS") || !getenv("RECALL_CLOUD_JOB") || !name || strncmp(name, "smallmac.", 9)) _exit(3);
    CFStringRef service = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    OSStatus one = add(service, "database-key", "Recall database key"), two = add(service, "media-key", "Recall media key");
    printf("KEYS %d %d\n", (int)one, (int)two);
    fflush(stdout);
    _exit(one || two ? 1 : 0);
}
