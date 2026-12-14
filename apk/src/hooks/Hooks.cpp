#include "hooks/Hooks.h"
#include "menu/Menu.h"
#include "ui/MenuView.h"

#include <android/log.h>

void installAndroidHooks() {
    __android_log_print(ANDROID_LOG_INFO, "Aetheric", "Android hooks installed");
}
