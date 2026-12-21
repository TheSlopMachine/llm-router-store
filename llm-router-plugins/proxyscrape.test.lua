local test = require("test")

local BASE = "https://api.proxyscrape.com/v2/?request=displayproxies&protocol="
local HTTP = BASE .. "http&timeout=10000&country=all&ssl=all&anonymity=all"
local SOCKS4 = BASE .. "socks4&timeout=10000&country=all"
local SOCKS5 = BASE .. "socks5&timeout=10000&country=all"

test.case("labels each feed with its scheme", function(t)
  t.http:on("GET", HTTP):reply(200, { body = "1.2.3.4:80\r\n" })
  t.http:on("GET", SOCKS4):reply(200, { body = "5.6.7.8:4145\r\n" })
  t.http:on("GET", SOCKS5):reply(200, { body = "9.9.9.9:1080\r\n" })

  local urls = {}
  for _, row in ipairs(t:fetch_proxies("proxyscrape")) do urls[#urls + 1] = row.url end
  table.sort(urls)

  t:equal(urls, { "http://1.2.3.4:80", "socks4://5.6.7.8:4145", "socks5://9.9.9.9:1080" })
end)

test.case("a failed feed keeps the others", function(t)
  t.http:on("GET", HTTP):reply(200, { body = "1.2.3.4:80\n" })
  t.http:on("GET", SOCKS4):fail("connection_reset")
  t.http:on("GET", SOCKS5):reply(429, { body = "" })

  t:equal(t:fetch_proxies("proxyscrape"), { { url = "http://1.2.3.4:80" } })
end)
