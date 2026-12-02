#!/usr/bin/env python3
"""Run the managed keybinding block in a Lua VM with stubbed `o`, `os`, `io` to prove it parses
and binds only when the plugin is enabled and present. Needs `lupa` (optional)."""
import sys
try:
    import lupa
except ImportError:
    print("SKIP lupa not installed")
    sys.exit(77)

bindings, home, expect = sys.argv[1], sys.argv[2], sys.argv[3]  # expect: bound[:N] | unbound
want = int(expect.split(":")[1]) if ":" in expect else 1
lua = lupa.LuaRuntime(unpack_returned_tuples=True)
lua.execute(f'''
  calls = {{}}
  o = {{ bind = function(keys, desc, cmd) if desc:sub(1, 10) == "Grok Build" then calls[#calls+1] = keys .. "|" .. desc .. "|" .. cmd end end }}
  local real_getenv = os.getenv
  os.getenv = function(k) if k == "HOME" then return "{home}" elseif k == "XDG_CONFIG_HOME" then return nil end return real_getenv(k) end
''')
lua.execute(open(bindings).read())
n = lua.eval("#calls")
if expect.startswith("bound"):
    assert n == want, f"expected {want} bindings, got {n}"
    for i in range(1, n + 1):
        print(lua.eval(f"calls[{i}]"))
else:
    assert n == 0, f"expected no binding, got {n}"
    print("no binding (as expected)")
