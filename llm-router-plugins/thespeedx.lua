-- Free proxy list from TheSpeedX (http.txt, socks4.txt, socks5.txt).
local plugin = require("plugin")
local errors = require("errors")

plugin.manifest {
  id = "theslopmachine/thespeedx-proxy-list",
  name = "TheSpeedX Proxy List",
  version = "5.0.0",
  api = "3.0",
  description = "Free proxy list from TheSpeedX (http.txt, socks4.txt, socks5.txt)",
  hosts = { "cdn.jsdelivr.net" },
}

local FEEDS = {
  { scheme = "http", url = "https://cdn.jsdelivr.net/gh/TheSpeedX/PROXY-List@master/http.txt" },
  { scheme = "socks4", url = "https://cdn.jsdelivr.net/gh/TheSpeedX/PROXY-List@master/socks4.txt" },
  { scheme = "socks5", url = "https://cdn.jsdelivr.net/gh/TheSpeedX/PROXY-List@master/socks5.txt" },
}

plugin.proxy_source("thespeedx", {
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
          local address = line:match("^%s*([^%s/]+:%d+)%s*$")
          if address then
            rows[#rows + 1] = { url = feed.scheme .. "://" .. address }
          end
        end
      end
    end
    ctx.log:debug("list served", { count = #rows })
    return rows
  end,
})
