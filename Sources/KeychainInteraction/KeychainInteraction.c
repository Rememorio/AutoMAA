#include "KeychainInteraction.h"
#include <Security/Security.h>

// The file-based macOS keychain can still prompt for an ACL change with a
// noninteractive LAContext. Only disable interaction in a one-shot push process.
bool AutoMAADisableKeychainInteraction(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return SecKeychainSetUserInteractionAllowed(false) == errSecSuccess;
#pragma clang diagnostic pop
}
