-- Free proxy list from the proxyscrape v2 API (http, socks4, socks5).
local plugin = require("plugin")
local errors = require("errors")

plugin.manifest {
  id = "theslopmachine/proxyscrape-proxy-list",
  name = "Proxyscrape Proxy List",
  version = "3.0.0",
  api = "3.0",
  description = "Free proxy list from proxyscrape v2 API (http, socks4, socks5)",
  hosts = { "api.proxyscrape.com" },
}

-- Only labeled feeds: protocol=all mixes protocols without labels, and the
-- ssl=yes/no splits are subsets of ssl=all.
local FEEDS = {
  { scheme = "http", url = "https://api.proxyscrape.com/v2/?request=displayproxies&protocol=http&timeout=10000&country=all&ssl=all&anonymity=all" },
  { scheme = "socks4", url = "https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks4&timeout=10000&country=all" },
  { scheme = "socks5", url = "https://api.proxyscrape.com/v2/?request=displayproxies&protocol=socks5&timeout=10000&country=all" },
}

plugin.proxy_source("proxyscrape", {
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
