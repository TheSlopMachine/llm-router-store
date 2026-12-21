local test = require("test")

local LIST_URL = "https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/all/data.json"

test.case("reads entries with their country", function(t)
  t.http:on("GET", LIST_URL):reply(200, { json = {
    { protocol = "http", ip = "1.2.3.4", port = 8080, geolocation = { country = "DE" } },
    { protocol = "socks5", ip = "5.6.7.8", port = 1080, geolocation = { country = "" } },
    { protocol = "ftp", ip = "9.9.9.9", port = 21 },
    { protocol = "http", ip = "1.1.1.1", port = "80" },
  } })

  local rows = t:fetch_proxies("proxifly")

  t:equal(rows, { { url = "http://1.2.3.4:8080", country = "DE" }, { url = "socks5://5.6.7.8:1080" } })
end)

test.case("a refused list serves nothing", function(t)
  t.http:on("GET", LIST_URL):reply(404, { body = "missing" })
  t:equal(t:fetch_proxies("proxifly"), {})
end)
