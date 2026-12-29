#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

namespace AethericOffsets {
struct VersionOffsets;
}

typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State *L);
typedef int (*lua_Continuation)(lua_State *L, int status);

static constexpr int AETHERIC_LUA_REGISTRYINDEX = -10000;
static constexpr int AETHERIC_LUA_ENVIRONINDEX = -10001;
static constexpr int AETHERIC_LUA_GLOBALSINDEX = -10002;
static constexpr int AETHERIC_LUA_MULTRET = -1;

static constexpr int AETHERIC_LUA_TNONE = -1;
static constexpr int AETHERIC_LUA_TNIL = 0;
static constexpr int AETHERIC_LUA_TBOOLEAN = 1;
static constexpr int AETHERIC_LUA_TLIGHTUSERDATA = 2;
static constexpr int AETHERIC_LUA_TNUMBER = 3;
static constexpr int AETHERIC_LUA_TVECTOR = 4;
static constexpr int AETHERIC_LUA_TSTRING = 5;
static constexpr int AETHERIC_LUA_TTABLE = 6;
static constexpr int AETHERIC_LUA_TFUNCTION = 7;
static constexpr int AETHERIC_LUA_TUSERDATA = 8;
static constexpr int AETHERIC_LUA_TTHREAD = 9;
static constexpr int AETHERIC_LUA_TBUFFER = 10;

typedef struct AethericLuaAPI {
    intptr_t slide;
    const AethericOffsets::VersionOffsets *offsets;
    lua_State *base_state;
    void *script_context;
    void *(*toobject)(lua_State *L, int idx);
    lua_State *(*newthread)(lua_State *L);
    void (*xpush)(lua_State *from, lua_State *to, int idx);
    void (*xmove)(lua_State *from, lua_State *to, int n);
    void *(*getthreaddata)(lua_State *L);
    void (*setthreaddata)(lua_State *L, void *data);
    int (*gettop)(lua_State *L);
    void (*settop)(lua_State *L, int idx);
    void (*pushvalue)(lua_State *L, int idx);
    void (*remove)(lua_State *L, int idx);
    void (*insert)(lua_State *L, int idx);
    void (*replace)(lua_State *L, int idx);
    int (*type)(lua_State *L, int idx);
    const char *(*typename_fn)(lua_State *L, int tp);
    int (*iscfunction)(lua_State *L, int idx);
    int (*isLfunction)(lua_State *L, int idx);
    const char *(*tolstring)(lua_State *L, int idx, size_t *len);
    int (*toboolean)(lua_State *L, int idx);
    double (*tonumberx)(lua_State *L, int idx, int *isnum);
    int (*tointegerx)(lua_State *L, int idx, int *isnum);
    size_t (*objlen)(lua_State *L, int idx);
    lua_CFunction (*tocfunction)(lua_State *L, int idx);
    void *(*touserdata)(lua_State *L, int idx);
    void *(*touserdatatagged)(lua_State *L, int idx, int tag);
    int (*getuserdatatag)(lua_State *L, int idx);
    void *(*newuserdatataggedwithmetatable)(lua_State *L, size_t sz, int tag);
    void (*pushnil)(lua_State *L);
    void (*pushnumber)(lua_State *L, double n);
    void (*pushinteger)(lua_State *L, int n);
    void (*pushlstring)(lua_State *L, const char *s, size_t len);
    void (*pushstring)(lua_State *L, const char *s);
    void (*pushboolean)(lua_State *L, int b);
    void (*pushcclosurek)(lua_State *L, lua_CFunction fn, const char *debugname, int nup, lua_Continuation cont);
    void (*pushlightuserdata)(lua_State *L, void *p, int tag);
    int (*pushthread)(lua_State *L);
    void (*createtable)(lua_State *L, int narr, int nrec);
    int (*gettable)(lua_State *L, int idx);
    int (*getfield)(lua_State *L, int idx, const char *k);
    int (*rawgetfield)(lua_State *L, int idx, const char *k);
    int (*rawget)(lua_State *L, int idx);
    int (*rawgeti)(lua_State *L, int idx, int n);
    void (*settable)(lua_State *L, int idx);
    void (*setfield)(lua_State *L, int idx, const char *k);
    void (*rawsetfield)(lua_State *L, int idx, const char *k);
    void (*rawset)(lua_State *L, int idx);
    void (*rawseti)(lua_State *L, int idx, int n);
    int (*getmetatable)(lua_State *L, int idx);
    int (*setmetatable)(lua_State *L, int idx);
    int (*getreadonly)(lua_State *L, int idx);
    void (*setreadonly)(lua_State *L, int idx, int enabled);
    void (*setsafeenv)(lua_State *L, int idx, int enabled);
    int (*setfenv)(lua_State *L, int idx);
    void (*getfenv)(lua_State *L, int idx);
    int (*next)(lua_State *L, int idx);
    const char *(*getupvalue)(lua_State *L, int funcindex, int n);
    const char *(*setupvalue)(lua_State *L, int funcindex, int n);
    int (*ref)(lua_State *L, int idx);
    void (*unref)(lua_State *L, int ref);
    int (*getref)(lua_State *L, int ref);
    void (*clonefunction)(lua_State *L, int idx);
    const char *(*namecallatom)(lua_State *L, int *atom);
    void (*call)(lua_State *L, int nargs, int nresults);
    int (*pcall)(lua_State *L, int nargs, int nresults, int errfunc);
    int (*luau_load)(lua_State *L, const char *chunkname, const char *data, size_t size, int env);
    void (*luaD_call)(lua_State *L, void *func, int nresults, int allowyield);
    int (*luaD_pcall)(lua_State *L, void (*func)(lua_State *, void *), void *u, ptrdiff_t oldtop, ptrdiff_t ef);
    void (*luaF_call)(lua_State *L, void *ud);
    void (*visitgco)(lua_State *L, void *context, bool (*visitor)(void *, void *, void *));
    void *(*newLclosure)(lua_State *L, int nelems, void *e, void *p);
    void *(*newCclosure)(lua_State *L, int nelems, void *e);
    void *(*copyProto)(lua_State *L, void *p);
    void *(*newLstr)(lua_State *L, const char *str, size_t len);
    void (*set_proto_caps)(lua_State *L, int idx, const uint64_t *capsPtr);
    int (*compile_and_load)(lua_State *L, const char *source, size_t len, const char *chunkname);
    int (*compile_source)(const char *source, size_t len, void (*cb)(const char *bc, size_t bcLen, void *ud), void *ud);
    int (*compile_to_bc)(const char *source, size_t len, void (*onOk)(const char *bc, size_t bcLen, void *ud), void (*onErr)(const char *err, size_t errLen, void *ud), void *ud);
    int (*load_compiled)(lua_State *L, const char *chunkname, const char *bc, size_t bcLen);
    int (*lua_error)(lua_State *L);
    int (*task_spawn)(lua_State *L);
    void (*sandbox_thread)(lua_State *L);
    uint32_t (*get_identity)(lua_State *L);
    void (*set_identity)(lua_State *L, uint32_t identity);
    uint64_t (*get_capabilities)(lua_State *L);
    void (*set_capabilities)(lua_State *L, uint64_t caps);
    void (*log_message)(const char *msg);
} AethericLuaAPI;
