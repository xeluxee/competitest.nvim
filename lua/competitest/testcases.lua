-- lua/competitest/testcases.lua
local luv = vim.uv or vim.loop
local gbc = require("competitest.config").get_buffer_config
local utils = require("competitest.utils")

local M = {
	single_file = {}, -- methods for loading/writing testcases, single msgpack file
	io_files = {},    -- methods for loading/writing testcases as pairs of files
}

--------------------- Helpers (robust cross-platform path handling) ---------------------

-- Check if a path is absolute (handles Unix, Windows drive letter, and UNC)
local function is_absolute(path)
	if not path or path == "" then
		return false
	end
	-- Unix-like absolute
	if path:sub(1, 1) == "/" or path:sub(1,1) == "\\" then
		return true
	end
	-- Windows drive letter, e.g. C:\ or C:/
	if path:match("^[A-Za-z]:[/\\]") then
		return true
	end
	-- UNC paths starting with //
	if path:match("^//") then
		return true
	end
	return false
end

-- Convert to absolute path (normalize). Use vim.fn.fnamemodify(":p").
-- This is safe for both files and directories.
local function to_abs(path)
	if not path or path == "" then
		return path
	end
	-- Let vim normalize ~ and relative paths
	local ok, abs = pcall(vim.fn.fnamemodify, path, ":p")
	if ok and abs then
		return abs
	end
	-- fallback: return original
	return path
end

-- Ensure directory path ends with '/' (use forward slash; both OS accept)
local function ensure_trailing_slash(dir)
	if not dir or dir == "" then
		return dir
	end
	if dir:sub(-1) ~= "/" and dir:sub(-1) ~= "\\" then
		return dir .. "/"
	end
	return dir
end

-- Join directory and name safely: if 'name' is absolute, return its absolute version;
-- otherwise prefix with directory (directory must already have trailing slash).
local function join_dir_file(dir, name)
	if not name then
		return nil
	end
	if is_absolute(name) then
		return to_abs(name)
	end
	dir = dir or ""
	return dir .. name
end

-- Get parent/dirname of a path
local function parent_dir(path)
	if not path or path == "" then
		return ""
	end
	return vim.fn.fnamemodify(path, ":h")
end

--------------------- Types (for annotations) ---------------------
---Partial testcase: either input or output (or both) can be nil
---@class (exact) competitest.PartialTestcase
---@field input string? testcase input or nil
---@field output string? testcase output or nil

---Full testcase: both input and output defined
---@class (exact) competitest.FullTestcase: competitest.PartialTestcase
---@field input string
---@field output string

---@alias competitest.TcTable table<integer, competitest.PartialTestcase>

--------------------- SINGLE FILE METHODS ---------------------

---Load testcases from a single msgpack-encoded file
---@param filepath string
---@return competitest.TcTable
function M.single_file.load(filepath)
	filepath = to_abs(filepath)
	-- use utils.load_file_as_string to read; keep original behavior:
	local msg = utils.load_file_as_string(filepath) or vim.mpack.encode({})
	return vim.mpack.decode(msg)
end

---Write testcases to a single msgpack-encoded file (or delete if empty)
---@param filepath string
---@param tctbl competitest.TcTable
function M.single_file.write(filepath, tctbl)
	-- normalize entries (same as original behavior)
	for tcnum, tc in pairs(tctbl) do
		if tc.input == "" then tc.input = nil end
		if tc.output == "" then tc.output = nil end
		if not tc.input and not tc.output then
			tctbl[tcnum] = nil
		end
	end

	filepath = to_abs(filepath)
	-- if empty table, delete file if exists
	if next(tctbl) == nil then
		if utils.does_file_exist(filepath) then
			utils.delete_file(filepath)
		end
		return
	end

	-- ensure parent directory exists before writing
	local parent = parent_dir(filepath)
	if parent and parent ~= "" then
		utils.create_directory(parent)
	end
	utils.write_string_on_file(filepath, vim.mpack.encode(tctbl))
end

--------------------- IO FILES (pairs of input/output files) ---------------------

---internal: get testcase number from filename using provided lua pattern
local function match_number(filename, match)
	if not filename or not match then
		return nil
	end
	local list = { string.match(filename, match) }
	local value = list[1]
	for _, v in ipairs(list) do
		if v ~= value then
			return nil
		end
	end
	return tonumber(value)
end

---Load testcases from pairs of input/output files in a directory
---@param directory string directory where testcases files are stored (may be relative or absolute)
---@param input_file_match string lua pattern for input file (use (%d+) to match testcase number)
---@param output_file_match string lua pattern for output file
---@return competitest.TcTable
function M.io_files.load(directory, input_file_match, output_file_match)
	-- normalize directory once (do NOT try to absolute-ify file names later)
	directory = to_abs(directory or "")
	directory = ensure_trailing_slash(directory)

	-- try to open directory
	local dir_handle = luv.fs_opendir(directory)
	if not dir_handle then
		return {}
	end

	local tctbl = {}
	while true do
		local entries = luv.fs_readdir(dir_handle)
		if entries == nil then break end
		-- entries is an array of directory entries; iterate each entry
		for _, ent in ipairs(entries) do
			if ent and ent.type == "file" then
				local name = ent.name
				-- absolute filepath is directory + name (name is just filename)
				local filepath = join_dir_file(directory, name)

				-- check input pattern
				local tcnum = match_number(name, input_file_match)
				if tcnum then
					tctbl[tcnum] = tctbl[tcnum] or {}
					tctbl[tcnum].input = utils.load_file_as_string(filepath)
				else
					-- check output pattern
					tcnum = match_number(name, output_file_match)
					if tcnum then
						tctbl[tcnum] = tctbl[tcnum] or {}
						tctbl[tcnum].output = utils.load_file_as_string(filepath)
					end
				end
			end
		end
	end

	assert(luv.fs_closedir(dir_handle), "CompetiTest.nvim: io_files.load: unable to close '" .. tostring(directory) .. "'")
	return tctbl
end

---Write or delete a single file based on content
local function _write_or_delete_file(fpath, content)
	if not content or content == "" then
		if utils.does_file_exist(fpath) then
			utils.delete_file(fpath)
		end
		return
	end
	-- ensure parent directory exists
	local parent = parent_dir(fpath)
	if parent and parent ~= "" then
		utils.create_directory(parent)
	end
	utils.write_string_on_file(fpath, content)
end

---Write testcases as pairs of files
---@param directory string base directory where testcases files will be stored (may be relative or absolute)
---@param tctbl competitest.TcTable
---@param input_file_format string format for naming input files (use %d for testcase number)
---@param output_file_format string format for naming output files (use %d)
function M.io_files.write(directory, tctbl, input_file_format, output_file_format)
	directory = to_abs(directory or "")
	directory = ensure_trailing_slash(directory)

	for tcnum, tc in pairs(tctbl) do
		-- produce filenames by formatting the provided format strings
		local in_name = string.format(input_file_format, tcnum)
		local out_name = string.format(output_file_format, tcnum)

		-- if formatted name is absolute, use it as-is; otherwise prefix with directory
		local in_path = is_absolute(in_name) and to_abs(in_name) or (directory .. in_name)
		local out_path = is_absolute(out_name) and to_abs(out_name) or (directory .. out_name)

		_write_or_delete_file(in_path, tc.input)
		_write_or_delete_file(out_path, tc.output)
	end
end

---Compute lua pattern from CompetiTest format string (used by load_eval_format_string)
local function compute_match_from_format(format, filepath)
	local format_parts = vim.split(format, "$(TCNUM)", { plain = true })
	for i, str in ipairs(format_parts) do
		-- evaluate modifiers using utils.eval_string (filepath should be absolute so eval works predictably)
		local evaluated = utils.eval_string(filepath, str)
		if not evaluated then
			return nil
		end
		-- We will match on the filename (entry.name), so escape any magic chars in evaluated part.
		format_parts[i] = string.gsub(evaluated, "([^%w])", "%%%1")
	end
	return "^" .. table.concat(format_parts, "(%d+)") .. "$"
end

---Compute format string with %d from CompetiTest modifiers (used by write_eval_format_string)
local function compute_format_from_format(format, filepath)
	local format_parts = vim.split(format, "$(TCNUM)", { plain = true })
	for i, str in ipairs(format_parts) do
		local evaluated = utils.eval_string(filepath, str)
		if not evaluated then
			return nil
		end
		-- escape percent signs because we'll use string.format later
		format_parts[i] = string.gsub(evaluated, "%%", "%%%%")
	end
	return table.concat(format_parts, "%d")
end

---Load testcases using CompetiTest format strings to detect input/output filenames
---@param directory string directory where testcases files are stored
---@param filepath string absolute path of file to which testcases belong (used for eval_string)
---@param input_file_format string format string with CompetiTest modifiers
---@param output_file_format string format string with CompetiTest modifiers
---@return competitest.TcTable
function M.io_files.load_eval_format_string(directory, filepath, input_file_format, output_file_format)
	-- normalize directory and filepath
	directory = to_abs(directory or "")
	directory = ensure_trailing_slash(directory)
	filepath = to_abs(filepath or "")

	local input_file_match = compute_match_from_format(input_file_format, filepath)
	local output_file_match = compute_match_from_format(output_file_format, filepath)
	if not input_file_match or not output_file_match then
		return {}
	end
	return M.io_files.load(directory, input_file_match, output_file_match)
end

---Write testcases using CompetiTest format strings
---@param directory string directory where testcases files will be stored
---@param tctbl competitest.TcTable
---@param filepath string absolute path of file to which testcases belong (used for eval_string)
---@param input_file_format string format string with CompetiTest modifiers
---@param output_file_format string format string with CompetiTest modifiers
function M.io_files.write_eval_format_string(directory, tctbl, filepath, input_file_format, output_file_format)
	-- normalize
	directory = to_abs(directory or "")
	directory = ensure_trailing_slash(directory)
	filepath = to_abs(filepath or "")

	local evaluated_input_format = compute_format_from_format(input_file_format, filepath)
	local evaluated_output_format = compute_format_from_format(output_file_format, filepath)
	if not evaluated_input_format or not evaluated_output_format then
		return -- bad formatting
	end
	-- delegate to io_files.write (which will handle absolute vs relative filenames)
	M.io_files.write(directory, tctbl, evaluated_input_format, evaluated_output_format)
end

--------------------- BUFFER-RELATED HELPERS ---------------------

---Get the path where testcases associated with a buffer are kept
---@param bufnr integer
---@return string absolute path directory (with trailing slash)
local function buf_get_testcases_path(bufnr)
	-- Use buf call so expand("%") refers to buffer name
	local path = vim.api.nvim_buf_call(bufnr, function()
		-- %:p:h is the buffer file's directory (absolute if buffer has name)
		-- append configured testcases_directory (may be relative)
		local base = vim.fn.expand("%:p:h")
		local tcdir = gbc(bufnr).testcases_directory or ""
		-- If tcdir is absolute (user configured absolute directory), use it as-is; otherwise join
		if is_absolute(tcdir) then
			return to_abs(tcdir)
		end
		-- join base dir and tcdir
		local joined = base
		if joined == "" then
			joined = tcdir
		else
			if tcdir ~= "" then
				-- ensure trailing slash handled by ensure_trailing_slash below
				joined = joined .. "/" .. tcdir
			end
		end
		return joined
	end)
	-- normalize to absolute and ensure trailing slash
	path = to_abs(path or "")
	path = ensure_trailing_slash(path)
	return path
end

--------------------- BUFFER METHODS (wrappers) ---------------------

---Load testcases from single msgpack-encoded file associated with buffer
---@param bufnr integer
---@return competitest.TcTable
function M.single_file.buf_load(bufnr)
	local filepath = buf_get_testcases_path(bufnr) .. utils.buf_eval_string(bufnr, gbc(bufnr).testcases_single_file_format, nil)
	return M.single_file.load(filepath)
end

---Write testcases to single msgpack-encoded file associated with buffer
---@param bufnr integer
---@param tctbl competitest.TcTable
function M.single_file.buf_write(bufnr, tctbl)
	local filepath = buf_get_testcases_path(bufnr) .. utils.buf_eval_string(bufnr, gbc(bufnr).testcases_single_file_format, nil)
	M.single_file.write(filepath, tctbl)
end

---Load testcases from pairs of input/output files associated with buffer
---@param bufnr integer
---@return competitest.TcTable
function M.io_files.buf_load(bufnr)
	return M.io_files.load_eval_format_string(
		buf_get_testcases_path(bufnr),
		to_abs(vim.api.nvim_buf_get_name(bufnr)),
		gbc(bufnr).testcases_input_file_format,
		gbc(bufnr).testcases_output_file_format
	)
end

---Write testcases to pairs of input/output files associated with buffer
---@param bufnr integer
---@param tctbl competitest.TcTable
function M.io_files.buf_write(bufnr, tctbl)
	M.io_files.write_eval_format_string(
		buf_get_testcases_path(bufnr),
		tctbl,
		to_abs(vim.api.nvim_buf_get_name(bufnr)),
		gbc(bufnr).testcases_input_file_format,
		gbc(bufnr).testcases_output_file_format
	)
end

---Write a single testcase pair (input+output) associated with buffer
---@param bufnr integer
---@param tcnum integer
---@param input nil | "" | string
---@param output nil | "" | string
function M.io_files.buf_write_pair(bufnr, tcnum, input, output)
	M.io_files.buf_write(bufnr, { [tcnum] = { input = input, output = output } })
end

--------------------- MISC (high level) ---------------------

---Get all testcases associated with a buffer (auto-detect storage mode if enabled)
---@param bufnr integer
---@return competitest.TcTable
function M.buf_get_testcases(bufnr)
	local loader1 = M.io_files.buf_load
	local loader2 = M.single_file.buf_load
	if gbc(bufnr).testcases_use_single_file then
		loader1, loader2 = loader2, loader1
	end

	local tctbl = loader1(bufnr)
	if next(tctbl) == nil and gbc(bufnr).testcases_auto_detect_storage then
		tctbl = loader2(bufnr)
	end
	return tctbl
end

---Write testcases associated with buffer
---@param bufnr integer
---@param tctbl competitest.TcTable
---@param use_single_file boolean | nil
function M.buf_write_testcases(bufnr, tctbl, use_single_file)
	if use_single_file == nil then
		use_single_file = gbc(bufnr).testcases_use_single_file
	end

	if use_single_file then
		M.single_file.buf_write(bufnr, tctbl)
	else
		M.io_files.buf_write(bufnr, tctbl)
	end
end

return M
