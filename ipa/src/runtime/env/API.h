#pragma once

#include "runtime/bridge/LuaAPI.h"
#include <string>
#include <vector>

void AethericRegisterEnvAPI(lua_State *L, const AethericLuaAPI *api);
void AethericAttachThreadEnv(lua_State *L);
int AethericEnvGeneration(void);
int AethericEnvHelperType(lua_State *L, const char *name);
void AethericPumpEnvFrame(lua_State *L);
void AethericPushGenv(lua_State *L);
void AethericResetEnvAPI(void);
std::vector<std::string> AethericDrainTeleportQueue(void);
bool AethericGameLoaded(void);
void AethericResetGameLoaded(void);
