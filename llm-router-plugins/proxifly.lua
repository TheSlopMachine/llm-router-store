-- Free proxy list from proxifly (proxies/all/data.json: http, https, socks4, socks5).
local plugin = require("plugin")

plugin.manifest {
  id = "theslopmachine/proxifly-proxy-list",
  name = "Proxifly Proxy List",
  version = "8.0.0",
  api = "3.0",
  description = "Free proxy list from proxifly (proxies/all/data.json; http/https/socks4/socks5)",
  hosts = { "cdn.jsdelivr.net" },
}

local LIST_URL = "https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/all/data.json"
local SCHEMES = { http = true, https = true, socks4 = true, socks5 = true }

plugin.proxy_source("proxifly", {
  every = "1h",
  fetch = function(ctx)
    local response = ctx.http:get(LIST_URL, { timeout = "30s" })
    if not response.ok then
      ctx.log:warn("list rejected", { status = response.status })
      return {}
    end
    local rows = {}
    for _, entry in ipairs(response:json()) do
      if type(entry) == "table" and SCHEMES[entry.protocol] and type(entry.ip) == "string" and type(entry.port) == "number" then
        local country = type(entry.geolocation) == "table" and entry.geolocation.country or nil
        rows[#rows + 1] = {
          url = entry.protocol .. "://" .. entry.ip .. ":" .. string.format("%d", entry.port),
          country = type(country) == "string" and country ~= "" and country or nil,
        }
      end
    end
    ctx.log:debug("list served", { count = #rows })
    return rows
  end,
})
