#include <Security/Security.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void *hand_over(void *nothing) {
    const char *name = getenv("RECALL_KEYCHAIN_SERVICE");
    if (!name || strncmp(name, "lostpicture.throwaway.", 22)) _exit(3);
    sleep(1);
    CFStringRef service = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    const void *keys[] = {kSecClass, kSecAttrService, kSecAttrAccount, kSecReturnData};
    const void *values[] = {kSecClassGenericPassword, service, CFSTR("database-key"), kCFBooleanTrue};
    CFDictionaryRef query = CFDictionaryCreate(NULL, keys, values, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFTypeRef found = NULL;
    OSStatus status = SecItemCopyMatching(query, &found);
    if (status || CFDataGetLength(found) != 32) {
        printf("NOKEY %d\n", (int)status);
        fflush(stdout);
        _exit(1);
    }
    printf("KEY ");
    for (int i = 0; i < 32; i++) printf("%02x", CFDataGetBytePtr(found)[i]);
    printf("\n");
    fflush(stdout);
    _exit(0);
}

__attribute__((constructor)) static void start(void) {
    pthread_t thread;
    if (pthread_create(&thread, NULL, hand_over, NULL)) _exit(4);
}
