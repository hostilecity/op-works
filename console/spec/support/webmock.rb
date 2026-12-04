# Connection tests talk to providers over HTTPS (P1-INTEGRATIONS). No spec reaches a real host: each stubs what it needs.
require "webmock/rspec"

WebMock.disable_net_connect!(allow_localhost: true)
