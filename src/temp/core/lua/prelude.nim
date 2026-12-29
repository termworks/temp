## Compiled-in Lua prelude defining the `temp` module namespace.

const TempPrelude* = """
local temp = {}

temp.templates = {}
temp.__user_templates = {}
temp.__loading_manifests = false
temp.__root = ""
temp.__owner = ""

function temp.template(name, spec)
  if type(name) ~= "string" or name == "" then
    error("temp.template requires a template name", 2)
  end
  if type(spec) ~= "table" then
    error("temp.template('" .. tostring(name) .. "') requires a table", 2)
  end
  if temp.__loading_manifests and temp.__user_templates[name] then
    return
  end
  spec.name = name
  spec.__root = temp.__root or ""
  if temp.__dir and temp.__dir ~= "" then
    spec.__dir = temp.__dir
  end
  temp.templates[name] = spec
  if not temp.__loading_manifests then
    temp.__user_templates[name] = true
  end
end

temp.store = {}
temp.skills = {
  audit = {},
  hubs = {},
}
temp.agents = {}
temp.ui = {
  colors = {},
}
temp.tui = {
  colors = {},
  icons = {},
  decor = {},
  keys = {
    templates = {},
    agents = {},
    skills = {},
    rules = {},
  },
}
temp.decor = temp.tui.decor

temp.placeholders = {}

temp.on = {}
temp.on._apply = {}
function temp.on.apply(handler)
  if type(handler) ~= "function" then
    error("temp.on.apply requires a function", 2)
  end
  temp.on._apply[#temp.on._apply + 1] = handler
end

temp.checks = {}
temp.filters = {}

local function scope()
  return temp.__owner or ""
end

local function append(into, handler, what)
  if type(handler) ~= "function" then
    error("temp.on." .. what .. " requires a function", 3)
  end
  local key = scope()
  into[key] = into[key] or {}
  into[key][#into[key] + 1] = handler
end

function temp.on.check(handler)
  append(temp.checks, handler, "check")
end

function temp.on.file(handler)
  append(temp.filters, handler, "file")
end

_G.temp = temp
package.loaded["temp"] = temp
return temp
"""
