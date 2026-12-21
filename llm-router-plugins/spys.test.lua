local test = require("test")

test.case("reads the country and the https flag", function(t)
  t.http:on("GET", "https://spys.me/proxy.txt"):reply(200, { body = table.concat({
    "Proxy list header",
    "77.37.209.86:1081 RU-H -",
    "1.2.3.4:8080 US-A-S +",
  }, "\n") })
  t.http:on("GET", "https://spys.me/socks.txt"):reply(200, { body = "5.6.7.8:1080 DE-N -\n" })

  local rows = t:fetch_proxies("spys")
  table.sort(rows, function(left, right) return left.url < right.url end)

  t:equal(rows, {
    { url = "http://77.37.209.86:1081", country = "RU" },
    { url = "https://1.2.3.4:8080", country = "US" },
    { url = "socks5://5.6.7.8:1080", country = "DE" },
  })
end)

test.case("a failed feed keeps the others", function(t)
  t.http:on("GET", "https://spys.me/proxy.txt"):fail("dns_resolution")
  t.http:on("GET", "https://spys.me/socks.txt"):reply(200, { body = "5.6.7.8:1080 DE-N -\n" })

  t:equal(t:fetch_proxies("spys"), { { url = "socks5://5.6.7.8:1080", country = "DE" } })
end)
