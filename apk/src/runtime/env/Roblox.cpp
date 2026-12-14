#include "runtime/env/Internal.h"
#include "ui/MenuView.h"

namespace {

int l_setclipboard(lua_State *L) {
    const char *s = gEnvLua.tolstring(L, 1, nullptr);
    if (s) {
        ModMenuManager::setClipboardText(s);
    }
    return 0;
}

int l_noop(lua_State *L) {
    (void)L;
    return 0;
}

}

void envRegisterRobloxAndDrawingLibs(lua_State *L, int envIdx) {
    envRegisterFunction(L, envIdx, "setclipboard", l_setclipboard);
    envRegisterFunction(L, envIdx, "setrbxclipboard", l_setclipboard);
    envRegisterFunction(L, envIdx, "rconsoleprint", l_noop);
    gEnvLua.settop(L, envIdx);
}

void envInstallEngineHooks(void) {
}

void envEnsureLazyLuaHooks(lua_State *L) {
    (void)L;
}

void envPumpNetworkingAndDrawingFrame(lua_State *L) {
    (void)L;
}

void envResetRobloxAndDrawingState(void) {
}
