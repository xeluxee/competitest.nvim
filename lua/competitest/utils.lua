local luv = vim.uv and vim.uv or vim.loop
local M = {}

---Show a CompetiTest notification with `vim.notify()`
---@param msg string message to display
---@param log_level string? a log level among the ones available in `vim.log.levels`, when `nil` it defaults to `ERROR`
function M.notify(msg, log_level)
	vim.notify("CompetiTest.nvim: " .. msg, vim.log.levels[log_level or "ERROR"], { title = "CompetiTest" })
end

---@alias competitest.StringModifier # CompetiTest string modifier
---| string string to replace a modifier with
---| fun(arg: any?): string function accepting up to one argument and returning a string to replace a modifier with

---@alias competitest.StringModifiersTable table<string, competitest.StringModifier> table associating modifiers name to CompetiTest string modifiers

---Convert a string with CompetiTest modifiers into a formatted string
---@param str string the string to format
---@param modifiers competitest.StringModifiersTable
---@param argument any? argument of function modifiers
---@return string? # the converted string, or `nil` on failure
function M.format_string_modifiers(str, modifiers, argument)
	---@type string[]
	local evaluated_str = {}
	local mod_start = 0 -- modifier starting position (0 means idle state)
	for i = 1, #str do
		local c = string.sub(str, i, i) -- current character
		if mod_start == -1 then -- if mod_start is -1 an opening parentheses is expected because a dollar was just encountered
			if c == "(" then
				mod_start = i
			else
				M.notify("format_string_modifiers: '$' isn't followed by '(' in the following string!\n" .. str)
				return nil
			end
		elseif mod_start == 0 then
			if c == "$" then
				mod_start = -1 -- wait for parentheses
			else
				table.insert(evaluated_str, c)
			end
		elseif mod_start ~= 0 and c == ")" then
			local mod = string.sub(str, mod_start + 1, i - 1)
			local replacement = modifiers[mod]
			if type(replacement) == "string" then
				table.insert(evaluated_str, replacement)
			elseif type(replacement) == "function" then
				table.insert(evaluated_str, replacement(argument))
			else
				M.notify("format_string_modifiers: unrecognized modifier $(" .. mod .. ")")
				return nil
			end
			mod_start = 0
		end
	end
	return table.concat(evaluated_str)
end

---CompetiTest file-format modifiers
---@type competitest.StringModifiersTable
M.file_format_modifiers = {
	-- $(): replace it with a dollar
	[""] = "$",

	-- $(HOME): user home directory
	["HOME"] = function()
		return luv.os_homedir()
	end,

	-- $(FNAME): file name
	["FNAME"] = function(filepath)
		return vim.fn.fnamemodify(filepath, ":t")
	end,

	-- $(FNOEXT): file name without extension
	["FNOEXT"] = function(filepath)
		return vim.fn.fnamemodify(filepath, ":t:r")
	end,

	-- $(FEXT): file extension
	["FEXT"] = function(filepath)
		return vim.fn.fnamemodify(filepath, ":e")
	end,

	-- $(FABSPATH): absolute path of current file
	["FABSPATH"] = function(filepath)
		return filepath
	end,

	-- $(ABSDIR): absolute path of folder that contains file
	["ABSDIR"] = function(filepath)
		return vim.fn.fnamemodify(filepath, ":p:h")
	end,

	-- $(TCNUM): testcase number; it will be set later
	["TCNUM"] = "",
}

---Convert a string with CompetiTest file-format modifiers into a formatted string
---@param filepath string absolute file path, to evaluate string from
---@param str string the string to evaluate
---@return string? # the converted string, or `nil` on failure
function M.eval_string(filepath, str)
	return M.format_string_modifiers(str, M.file_format_modifiers, filepath)
end

---Convert a string with CompetiTest file-format modifiers into a formatted string, but considering the given buffer
---@param bufnr integer buffer number, representing the buffer to evaluate string from
---@param str string the string to evaluate
---@param tcnum integer | string | nil testcase number or identifier
---@return string? # the converted string, or `nil` on failure
function M.buf_eval_string(bufnr, str, tcnum)
	M.file_format_modifiers["TCNUM"] = tostring(tcnum or "") -- testcase number
	return M.eval_string(vim.api.nvim_buf_get_name(bufnr), str)
end

---Expand and normalize a file path
---Expands `~` to home directory and converts to absolute path
---@param path string file path to expand and normalize
---@return string # expanded and normalized absolute path
function M.normalize_path(path)
	-- Expand ~ to home directory
	local expanded_path = path
	if string.sub(path, 1, 1) == "~" then
		expanded_path = luv.os_homedir() .. string.sub(path, 2)
	end

	-- Convert to absolute path
	local absolute_path = vim.fn.fnamemodify(expanded_path, ":p")

	-- Normalize path (resolve . and .., remove redundant separators)
	local normalized = luv.fs_realpath(absolute_path)
	return normalized or absolute_path
end

---Resolve a path configuration option that can be relative or absolute
---If path starts with ~ or /, treat it as absolute and expand ~
---Otherwise, return it as-is to be treated as relative to base directory
---@param path string path from configuration
---@param base_dir string base directory for relative paths
---@return string # resolved path
function M.resolve_config_path(path, base_dir)
	if not path or path == "" then
		return base_dir
	end

	-- If path starts with ~ or /, it's absolute
	if string.sub(path, 1, 1) == "~" or string.sub(path, 1, 1) == "/" then
		return M.normalize_path(path)
	end

	-- Otherwise, it's relative to base_dir
	return base_dir .. "/" .. path
end

---Returns `true` if the given file exists, `false` otherwise
---@param filepath string
---@return boolean
function M.does_file_exist(filepath)
	return luv.fs_stat(filepath) ~= nil
end

---Returns the content of the specified file as a string, or `nil` if the given path is invalid
---@param filepath string
---@return string?
function M.load_file_as_string(filepath)
	local fd = luv.fs_open(filepath, "r", 438)
	if fd == nil then
		return nil
	end
	local stat = assert(luv.fs_fstat(fd), "CompetiTest.nvim: load_file_as_string: cannot stat file '" .. filepath .. "'")
	local content = assert(luv.fs_read(fd, stat.size, 0), "CompetiTest.nvim: load_file_as_string: cannot read file '" .. filepath .. "'")
	assert(luv.fs_close(fd), "CompetiTest.nvim: load_file_as_string: unable to close '" .. filepath .. "'")
	content = string.gsub(content, "\r\n", "\n") -- convert CRLF to LF
	return content
end

---Create the specified directory if it doesn't exist
---@param dirpath string directory absolute path
function M.create_directory(dirpath)
	if not luv.fs_opendir(dirpath) then
		dirpath = string.gsub(dirpath, "[/\\]+$", "") -- trim trailing slashes
		local upper_dir = vim.fn.fnamemodify(dirpath, ":h")
		if upper_dir ~= dirpath then
			M.create_directory(upper_dir)
		end
		if not luv.fs_opendir(dirpath) then -- handle single and double dot in paths
			assert(luv.fs_mkdir(dirpath, 493), "CompetiTest.nvim: create_directory: cannot create directory '" .. dirpath .. "'")
		end
	end
end

---Write the content of the given string on a file
---@param filepath string
---@param content string
function M.write_string_on_file(filepath, content)
	M.create_directory(vim.fn.fnamemodify(filepath, ":h"))
	local fd = assert(luv.fs_open(filepath, "w", 420), "CompetiTest.nvim: write_string_on_file: cannot open file '" .. filepath .. "'")
	assert(luv.fs_write(fd, content, 0), "CompetiTest.nvim: write_string_on_file: cannot write on file '" .. filepath .. "'")
	assert(luv.fs_close(fd), "CompetiTest.nvim: write_string_on_file: unable to close '" .. filepath .. "'")
end

---Delete the given file
---@param filepath string
function M.delete_file(filepath)
	assert(luv.fs_unlink(filepath), "CompetiTest.nvim: delete_file: cannot delete file '" .. filepath .. "'")
end

---Get Neovim UI width and height
---@return integer width, integer height width (number of columns) and height (number of rows)
function M.get_ui_size()
	local height = vim.o.lines - vim.o.cmdheight
	if vim.o.laststatus ~= 0 then
		height = height - 1
	end
	return vim.o.columns, height
end

return M
