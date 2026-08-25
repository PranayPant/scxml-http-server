import Config

# In the test environment, bind the HTTP listener to port 0 so the OS assigns
# a free ephemeral port. E2E tests (`mix test --only e2e`) discover the actual
# bound port at runtime via ThousandIsland; unit/contract tests use `Plug.Test`
# and never touch the real listener, so a random port is harmless.
config :scxml_http_engine, ScxmlHttpEngine.Router, port: 0
