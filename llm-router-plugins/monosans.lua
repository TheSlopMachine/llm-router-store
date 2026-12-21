-- Free proxy list from monosans (proxies/all.txt: http, https, socks4, socks5).
local plugin = require("plugin")

plugin.manifest {
  id = "theslopmachine/monosans-proxy-list",
  name = "Monosans Proxy List",
  version = "5.0.0",
  api = "3.0",
  description = "Free proxy list from monosans (proxies/all.txt; http/socks4/socks5)",
  hosts = { "cdn.jsdelivr.net" },
}

local LIST_URL = "https://cdn.jsdelivr.net/gh/monosans/proxy-list@main/proxies/all.txt"
local SCHEMES = { http = true, https = true, socks4 = true, socks5 = true }

plugin.proxy_source("monosans", {
  every = "1h",
  fetch = function(ctx)
    local response = ctx.http:get(LIST_URL, { timeout = "30s" })
    if not response.ok then
      ctx.log:warn("list rejected", { status = response.status })
      return {}
    end
    local rows = {}
    for line in response:lines() do
      line = line:match("^%s*(.-)%s*$")
      local scheme, address = line:match("^(%a[%w]*)://([^%s/]+:%d+)$")
      if scheme == nil then
        scheme, address = "http", line:match("^([^%s/]+:%d+)$")
      end
      if address and SCHEMES[scheme] then
        rows[#rows + 1] = { url = scheme .. "://" .. address }
      end
    end
    ctx.log:debug("list served", { count = #rows })
    return rows
  end,
})
