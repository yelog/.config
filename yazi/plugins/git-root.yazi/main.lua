local directory = ya.sync(function()
	local current = cx.active.current
	local hovered = current.hovered
	if not hovered then return current.cwd end
	return hovered.cha.is_dir and hovered.url or hovered.url.parent
end)

local function entry()
	local output, err = Command("git")
		:cwd(tostring(directory().path))
		:arg({ "rev-parse", "--show-toplevel" })
		:output()
	if not output or not output.status.success then
		return ya.notify {
			title = "Git root",
			content = err and tostring(err) or "No Git working tree found",
			level = "warn",
			timeout = 3,
		}
	end

	local root = output.stdout:gsub("\r?\n$", "")
	ya.emit("cd", { Url(root), raw = true })
end

return { entry = entry }
