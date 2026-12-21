local test = require("test")

local LIST_URL = "https://cdn.jsdelivr.net/gh/monosans/proxy-list@main/proxies/all.txt"

test.case("reads schemed and bare lines", function(t)
  t.http:on("GET", LIST_URL):reply(200, { body = table.concat({
    "socks5://1.2.3.4:1080",
    "  5.6.7.8:3128  ",
    "ftp://9.9.9.9:21",
    "not a proxy",
  }, "\n") })

  local rows = t:fetch_proxies("monosans")

  t:equal(rows, { { url = "socks5://1.2.3.4:1080" }, { url = "http://5.6.7.8:3128" } })
end)

test.case("a refused list serves nothing", function(t)
  t.http:on("GET", LIST_URL):reply(503, { body = "busy" })
  t:equal(t:fetch_proxies("monosans"), {})
end)
