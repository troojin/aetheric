local out = {}
local function t(name, f)
    local ok, e = pcall(f)
    out[#out + 1] = name .. " " .. tostring(ok) .. " " .. (ok and "" or tostring(e))
end
local cases = {
    request = function() return request({Url = "https://httpbin.org/get"}).StatusCode end,
    setfpscap = function() return setfpscap(60) end,
    getscriptbytecode = function() return #getscriptbytecode(game:GetService("Players").LocalPlayer.PlayerScripts:FindFirstChildOfClass("LocalScript")) end,
    getnamecallmethod = function() return getnamecallmethod() end,
    Drawing = function() return Drawing.new("Line").Visible end,
}
for n, f in pairs(cases) do
    t("plain " .. n, f)
    t("coro " .. n, function() local c = coroutine.wrap(f) return c() end)
    t("spawn " .. n, function() local r; task.spawn(function() local ok, e = pcall(f) r = tostring(ok) .. tostring(e) end) task.wait() return r end)
    t("loadstring " .. n, function() local g = loadstring("return ...") return f(g()) end)
    t("env " .. n, function() local e = setmetatable({}, {__index = getfenv()}) setfenv(f, e) return f() end)
end
table.sort(out)
local s = table.concat(out, "\n")
print(s)
if setclipboard then setclipboard(s) end
