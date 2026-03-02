---Kattis submit provider
---@module "competitest.submit.providers.kattis"
local utils = require("competitest.utils")
local luv = vim.uv and vim.uv or vim.loop
local M = {}

M.name = "kattis"
M.supports_multiple_files = true

---Provider configuration
---@class KattisConfig
---@field config_file string? path to .kattisrc file
---@field username string?
---@field token string?
---@field hostname string?
---@field loginurl string?
---@field submissionurl string?
---@field submissionsurl string?
local config = {}

---Language mapping from file extensions to Kattis language names
---Based on kattis-cli/submit.py _LANGUAGE_GUESS
local LANGUAGE_GUESS = {
	["c"] = "C",
	["cc"] = "C++",
	["cpp"] = "C++",
	["cxx"] = "C++",
	["c++"] = "C++",
	["cs"] = "C#",
	["go"] = "Go",
	["hs"] = "Haskell",
	["java"] = "Java",
	["js"] = "JavaScript (Node.js)",
	["ts"] = "TypeScript",
	["kt"] = "Kotlin",
	["ml"] = "OCaml",
	["pas"] = "Pascal",
	["php"] = "PHP",
	["pl"] = "Prolog",
	["py"] = "Python 3",
	["rb"] = "Ruby",
	["rs"] = "Rust",
	["scala"] = "Scala",
	["sh"] = "Bash",
	["swift"] = "Swift",
	["lua"] = "Lua",
}

---Languages that need mainclass to be set as mainfile
local GUESS_MAINFILE = {
	["Ada"] = true,
	["Bash"] = true,
	["JavaScript (Node.js)"] = true,
	["Common Lisp"] = true,
	["Lua"] = true,
	["Pascal"] = true,
	["Perl"] = true,
	["PHP"] = true,
	["Python 2"] = true,
	["Python 3"] = true,
	["Ruby"] = true,
	["Rust"] = true,
}

---Languages that need mainclass to be set
local GUESS_MAINCLASS = {
	["Elixir"] = true,
	["Erlang"] = true,
	["Java"] = true,
	["Kotlin"] = true,
	["Scala"] = true,
}

---Parse .kattisrc configuration file
---@param filepath string path to .kattisrc file
---@return table? config parsed configuration or nil on failure
local function parse_kattisrc(filepath)
	local file = io.open(filepath, "r")
	if not file then
		return nil
	end

	local cfg = {
		user = {},
		kattis = {},
	}
	local current_section = nil

	for line in file:lines() do
		-- Skip comments and empty lines
		if not line:match("^%s*#") and not line:match("^%s*$") then
			-- Section header
			local section = line:match("^%[(.+)%]")
			if section then
				current_section = section
			else
				-- Key-value pair (supports both ':' and '=' delimiters)
				local key, value = line:match("^%s*([^:=]+)%s*[:=]%s*(.+)%s*$")
				if key and value and current_section then
					key = key:gsub("%s+$", "") -- trim trailing whitespace from key
					value = value:gsub("^%s+", ""):gsub("%s+$", "") -- trim whitespace from value
					if current_section == "user" then
						cfg.user[key] = value
					elseif current_section == "kattis" then
						cfg.kattis[key] = value
					end
				end
			end
		end
	end

	file:close()
	return cfg
end

---Find .kattisrc file in standard locations
---@return string? path to .kattisrc or nil if not found
local function find_kattisrc()
	local locations = {
		vim.fn.expand("~/.kattisrc"),
		"/usr/local/etc/kattisrc",
		".kattisrc", -- current directory
	}

	for _, path in ipairs(locations) do
		if vim.fn.filereadable(path) == 1 then
			return path
		end
	end

	return nil
end

---Setup and validate Kattis provider configuration
---@param cfg table configuration from competitest.setup()
---@return boolean success
---@return string? error message on failure
function M.setup(cfg)
	-- Find .kattisrc file
	local kattisrc_path = cfg.config_file or find_kattisrc()
	if not kattisrc_path then
		return false, "No .kattisrc file found. Download from https://open.kattis.com/download/kattisrc"
	end

	-- Parse configuration
	local kattisrc = parse_kattisrc(kattisrc_path)
	if not kattisrc then
		return false, "Failed to parse .kattisrc file"
	end

	-- Validate required fields
	if not kattisrc.user.username then
		return false, ".kattisrc missing username"
	end
	if not kattisrc.user.token and not kattisrc.user.password then
		return false, ".kattisrc missing token or password"
	end

	-- Store configuration
	config.username = kattisrc.user.username
	config.token = kattisrc.user.token
	config.password = kattisrc.user.password
	config.hostname = kattisrc.kattis.hostname or "open.kattis.com"
	config.loginurl = kattisrc.kattis.loginurl or ("https://" .. config.hostname .. "/login")
	config.submissionurl = kattisrc.kattis.submissionurl or ("https://" .. config.hostname .. "/submit")
	config.submissionsurl = kattisrc.kattis.submissionsurl or ("https://" .. config.hostname .. "/submissions")

	return true
end

---Check if provider can handle this submission
---@param bufnr integer buffer number
---@param opts competitest.SubmitOptions
---@return boolean can_submit
---@return string? reason if cannot submit
function M.can_submit(bufnr, opts)
	-- Check if buffer has a valid file
	local filepath = vim.api.nvim_buf_get_name(bufnr)
	if not filepath or filepath == "" then
		return false, "Buffer has no associated file"
	end

	-- Check if we have configuration
	if not config.username or not config.token then
		return false, "Kattis not configured. Run :CompetiTest setup or check .kattisrc"
	end

	return true
end

---Guess language from file extension
---@param filepath string
---@return string language Kattis language name
local function guess_language(filepath)
	local ext = vim.fn.fnamemodify(filepath, ":e"):lower()

	-- Try known mappings first
	if LANGUAGE_GUESS[ext] then
		return LANGUAGE_GUESS[ext]
	end

	-- Fallback: capitalize extension and use as-is
	-- e.g., "zig" -> "Zig", "odin" -> "Odin"
	-- Let Kattis validate if it's supported
	return ext:sub(1, 1):upper() .. ext:sub(2)
end

---Guess problem ID from filename
---@param filepath string
---@param opts competitest.SubmitOptions
---@return string? problem_id
local function guess_problem_id(filepath, opts)
	if opts.problem_id then
		return opts.problem_id
	end

	-- Extract from filename (without extension)
	local basename = vim.fn.fnamemodify(filepath, ":t:r")
	return basename:lower()
end

---Guess mainclass for languages that need it
---@param language string
---@param files string[]
---@return string? mainclass
local function guess_mainclass(language, files)
	if GUESS_MAINFILE[language] and #files > 1 then
		-- Return basename of first file
		return vim.fn.fnamemodify(files[1], ":t")
	end

	if GUESS_MAINCLASS[language] then
		-- For Java/Kotlin/Scala, try to find file with main() function
		for _, file in ipairs(files) do
			local content = table.concat(vim.fn.readfile(file), "\n")
			if language == "Kotlin" then
				-- Kotlin mainclass: capitalize first letter + "Kt"
				local basename = vim.fn.fnamemodify(file, ":t:r")
				return basename:sub(1, 1):upper() .. basename:sub(2) .. "Kt"
			elseif content:match(" main%s*%(") then
				-- Found main function
				return vim.fn.fnamemodify(file, ":t:r")
			end
		end

		-- Fallback: first file
		return vim.fn.fnamemodify(files[1], ":t:r")
	end

	return nil
end

---Login to Kattis (async)
---@param callback fun(cookies: string?) called with cookies file path or nil on failure
local function login_async(callback)
	local cookie_file = "/tmp/kattis_cookies_" .. vim.fn.getpid() .. ".txt"

	-- Build curl arguments
	local args = {
		"-sS",
		"-c", cookie_file,
		"-d", "user=" .. config.username,
		"-d", "script=true",
	}

	if config.token then
		table.insert(args, "-d")
		table.insert(args, "token=" .. config.token)
	elseif config.password then
		table.insert(args, "-d")
		table.insert(args, "password=" .. config.password)
	end

	table.insert(args, config.loginurl)

	-- Create pipes for stdout/stderr
	local stdout = luv.new_pipe(false)
	local stderr = luv.new_pipe(false)
	local stdout_data = {}
	local stderr_data = {}

	-- Spawn curl process
	local handle
	handle = luv.spawn("curl", {
		args = args,
		stdio = {nil, stdout, stderr}
	}, vim.schedule_wrap(function(code, signal)
		-- Process completed
		stdout:close()
		stderr:close()

		if code == 0 then
			callback(cookie_file)
		else
			callback(nil)
		end
	end))

	if not handle then
		callback(nil)
		return
	end

	-- Read stdout (must NOT be scheduled - needs to run before spawn callback)
	stdout:read_start(function(err, data)
		if err then
			return
		end
		if data then
			table.insert(stdout_data, data)
		end
	end)

	-- Read stderr (must NOT be scheduled - needs to run before spawn callback)
	stderr:read_start(function(err, data)
		if err then
			return
		end
		if data then
			table.insert(stderr_data, data)
		end
	end)
end

---Submit files to Kattis (async)
---@param files string[] list of file paths
---@param opts competitest.SubmitOptions
---@param callback fun(result: competitest.SubmissionResult)
function M.submit_multiple(files, opts, callback)
	-- Detect language (always returns something, never nil)
	local language = opts.language or guess_language(files[1])

	-- Detect problem ID
	local problem = guess_problem_id(files[1], opts)
	if not problem then
		vim.schedule(function()
			callback({
				success = false,
				message = "Could not detect problem ID",
			})
		end)
		return
	end

	-- Guess mainclass if needed
	local mainclass = opts.mainclass or guess_mainclass(language, files) or ""

	-- Login asynchronously
	login_async(function(cookies)
		if not cookies then
			vim.schedule(function()
				callback({
					success = false,
					message = "Login failed",
					error = "Check your .kattisrc credentials",
				})
			end)
			return
		end

		-- Build curl arguments for multipart form submission
		local args = {
			"-sS",
			"-b", cookies,
			"-F", "submit=true",
			"-F", "submit_ctr=2",
			"-F", "language=" .. language,
			"-F", "mainclass=" .. mainclass,
			"-F", "problem=" .. problem,
			"-F", "tag=",
			"-F", "script=true",
		}

		-- Add files
		for _, file in ipairs(files) do
			table.insert(args, "-F")
			table.insert(args, "sub_file[]=@" .. file)
		end

		table.insert(args, config.submissionurl)

		-- Create pipes for stdout/stderr
		local stdout = luv.new_pipe(false)
		local stderr = luv.new_pipe(false)
		local stdout_data = {}
		local stderr_data = {}

		-- Spawn curl process
		local handle
		handle = luv.spawn("curl", {
			args = args,
			stdio = {nil, stdout, stderr}
		}, vim.schedule_wrap(function(code, signal)
			-- Process completed
			stdout:close()
			stderr:close()

			-- Clean up cookies
			vim.fn.delete(cookies)

			if code ~= 0 then
				callback({
					success = false,
					message = "Submission request failed",
					error = table.concat(stderr_data, ""),
				})
				return
			end

			-- Parse submission ID from response
			local response = table.concat(stdout_data, "")
			local submission_id = response:match("Submission ID: (%d+)")

			if not submission_id then
				-- Submission failed - Kattis returned an error message instead of submission ID
				-- Clean up HTML tags for better readability
				local error_msg = response:gsub("<br />", "\n"):gsub("<[^>]+>", "")
				callback({
					success = false,
					message = "Kattis rejected submission",
					error = error_msg,
				})
				return
			end

			callback({
				success = true,
				submission_id = submission_id,
				message = string.format("Submitted %s to problem %s", #files == 1 and "file" or (#files .. " files"), problem),
			})
		end))

		if not handle then
			vim.schedule(function()
				callback({
					success = false,
					message = "Failed to spawn curl process",
				})
			end)
			return
		end

		-- Read stdout (must NOT be scheduled - needs to run before spawn callback)
		stdout:read_start(function(err, data)
			if err then
				return
			end
			if data then
				table.insert(stdout_data, data)
			end
		end)

		-- Read stderr (must NOT be scheduled - needs to run before spawn callback)
		stderr:read_start(function(err, data)
			if err then
				return
			end
			if data then
				table.insert(stderr_data, data)
			end
		end)
	end)
end

---Submit single file (wrapper around submit_multiple)
---@param bufnr integer
---@param opts competitest.SubmitOptions
---@param callback fun(result: competitest.SubmissionResult)
function M.submit(bufnr, opts, callback)
	local filepath = vim.api.nvim_buf_get_name(bufnr)
	M.submit_multiple({ filepath }, opts, callback)
end

---Get submission status using existing cookies (async, no login)
---@param submission_id string
---@param cookies string path to cookies file
---@param callback fun(status: competitest.SubmissionStatus?)
local function get_status_with_cookies(submission_id, cookies, callback)
	local url = string.format("%s/%s?json", config.submissionsurl, submission_id)

	-- Build curl arguments
	local args = {
		"-sS",
		"-b", cookies,
		url,
	}

	-- Create pipes for stdout/stderr
	local stdout = luv.new_pipe(false)
	local stderr = luv.new_pipe(false)
	local stdout_data = {}

	-- Spawn curl process
	local handle
	handle = luv.spawn("curl", {
		args = args,
		stdio = {nil, stdout, stderr}
	}, vim.schedule_wrap(function(code, signal)
		-- Process completed
		stdout:close()
		stderr:close()

		if code ~= 0 then
			callback(nil)
			return
		end

		-- Parse JSON response
		local response = table.concat(stdout_data, "")
		local ok, status = pcall(vim.json.decode, response)
		if not ok then
			callback(nil)
			return
		end

		-- Parse test case results from row_html
		local test_results = {}
		if status.row_html then
			for match in status.row_html:gmatch('<i class="([^"]*)"') do
				if match:match("accepted") then
					table.insert(test_results, "AC")
				elseif match:match("rejected") then
					table.insert(test_results, "WA")
				elseif match:match("is%-empty") then
					break
				end
			end
		end

		local testcase_total = status.row_html and (select(2, status.row_html:gsub("<i", "")) - 1) or 0

		-- Status mapping from kattis-cli
		local STATUS_MAP = {
			[0] = "New",
			[1] = "New",
			[2] = "Waiting for compile",
			[3] = "Compiling",
			[4] = "Waiting for run",
			[5] = "Running",
			[6] = "Judge Error",
			[8] = "Compile Error",
			[9] = "Run Time Error",
			[10] = "Memory Limit Exceeded",
			[11] = "Output Limit Exceeded",
			[12] = "Time Limit Exceeded",
			[13] = "Illegal Function",
			[14] = "Wrong Answer",
			[16] = "Accepted",
		}

		callback({
			status_id = status.status_id,
			status_text = STATUS_MAP[status.status_id] or ("Unknown (" .. status.status_id .. ")"),
			test_cases_done = status.testcase_index or 0,
			test_cases_total = testcase_total,
			test_results = test_results,
			done = status.status_id > 5, -- Running status is 5
		})
	end))

	if not handle then
		vim.schedule(function()
			callback(nil)
		end)
		return
	end

	-- Read stdout (must NOT be scheduled - needs to run before spawn callback)
	stdout:read_start(function(err, data)
		if err then
			return
		end
		if data then
			table.insert(stdout_data, data)
		end
	end)

	-- Read stderr (must NOT be scheduled - needs to run before spawn callback)
	stderr:read_start(function(err, data)
		if err then
			return
		end
		-- Stderr data not needed for status polling, but handle errors gracefully
	end)
end

---Get submission status (async) - logs in and calls get_status_with_cookies
---@param submission_id string
---@param callback fun(status: competitest.SubmissionStatus?)
function M.get_status(submission_id, callback)
	-- Login to get cookies asynchronously
	login_async(function(cookies)
		if not cookies then
			vim.schedule(function()
				callback(nil)
			end)
			return
		end

		-- Use the cookies to get status, then clean up
		get_status_with_cookies(submission_id, cookies, function(status)
			-- Clean up cookies after getting status
			vim.fn.delete(cookies)
			callback(status)
		end)
	end)
end

---Expose login_async for use by submit/init.lua
---@param callback fun(cookies: string?)
function M.login_async(callback)
	return login_async(callback)
end

return M
