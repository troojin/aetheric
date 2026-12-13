#pragma once

#include "runtime/bridge/LuaAPI.h"

void AethericRegisterEnvAPI(lua_State *L, const AethericLuaAPI *api);
void AethericAttachThreadEnv(lua_State *L);
void AethericPumpEnvFrame(lua_State *L);
void AethericPushGenv(lua_State *L);
void AethericResetEnvAPI(void);
