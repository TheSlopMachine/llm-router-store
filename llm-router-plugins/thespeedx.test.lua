local test = require("test")

local BASE = "https://cdn.jsdelivr.net/gh/TheSpeedX/PROXY-List@master/"

test.case("labels each feed with its scheme", function(t)
  t.http:on("GET", BASE .. "http.txt"):reply(200, { body = "1.2.3.4:80\njunk\n" })
  t.http:on("GET", BASE .. "socks4.txt"):reply(200, { body = "5.6.7.8:4145\n" })
  t.http:on("GET", BASE .. "socks5.txt"):reply(200, { body = "9.9.9.9:1080\n" })

  local urls = {}
  for _, row in ipairs(t:fetch_proxies("thespeedx")) do urls[#urls + 1] = row.url end
  table.sort(urls)

  t:equal(urls, { "http://1.2.3.4:80", "socks4://5.6.7.8:4145", "socks5://9.9.9.9:1080" })
  t.http:expect_done()
end)

test.case("a failed feed keeps the others", function(t)
  t.http:on("GET", BASE .. "http.txt"):fail("timeout")
  t.http:on("GET", BASE .. "socks4.txt"):reply(500, { body = "" })
  t.http:on("GET", BASE .. "socks5.txt"):reply(200, { body = "9.9.9.9:1080\n" })

  t:equal(t:fetch_proxies("thespeedx"), { { url = "socks5://9.9.9.9:1080" } })
end)
