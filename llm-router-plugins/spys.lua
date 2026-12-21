-- Free proxy list from spys.me (proxy.txt: http and https, socks.txt: socks5).
local plugin = require("plugin")
local errors = require("errors")

plugin.manifest {
  id = "theslopmachine/spys-proxy-list",
  name = "Spys Proxy List",
  version = "3.0.0",
  api = "3.0",
  description = "Free proxy list from spys.me (proxy.txt http/https, socks.txt socks5)",
  hosts = { "spys.me" },
}

local FEEDS = {
  { scheme = "http", url = "https://spys.me/proxy.txt" },
  { scheme = "socks5", url = "https://spys.me/socks.txt" },
}

plugin.proxy_source("spys", {
  every = "1h",
  fetch = function(ctx)
    local requests = {}
    for index, feed in ipairs(FEEDS) do
      requests[index] = { method = "GET", url = feed.url, options = { timeout = "30s" } }
    end
    local rows = {}
    for index, response in ipairs(ctx.http:all(requests)) do
      local feed = FEEDS[index]
      if errors.is(response, "transport") then
        ctx.log:warn("feed request fails", { endpoint = feed.scheme, reason = response.reason })
      elseif not response.ok then
        ctx.log:warn("feed rejected", { endpoint = feed.scheme, status = response.status })
      else
        for line in response:lines() do
          -- Lines look like "77.37.209.86:1081 RU-H -": address, then the
          -- country and flags. An S flag on the http list means https.
          local address, country, flags = line:match("^%s*([^%s:]+:%d+)%s+([A-Z][A-Z])%-(%S*)")
          if address then
            local scheme = feed.scheme
            if scheme == "http" and flags:find("S", 1, true) then
              scheme = "https"
            end
            rows[#rows + 1] = { url = scheme .. "://" .. address, country = country }
          end
        end
      end
    end
    ctx.log:debug("list served", { count = #rows })
    return rows
  end,
})
