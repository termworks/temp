local temp = require("temp")

temp.on.check(function(ctx)
  if temp.sys.has("nix") then
    return
  end
  temp.warn("nix is not installed, so the flake dev shell and .env.lua will not work here")

  local missing = {}
  for _, tool in ipairs({ "fol" }) do
    if not temp.sys.has(tool) then
      missing[#missing + 1] = tool
    end
  end
  if #missing > 0 then
    temp.warn("  and these are not on $PATH either: " .. table.concat(missing, ", "))
    temp.warn("  `make build` will not work until one of those is fixed")
  end
end)
