---Kattis submit provider
---@module "competitest.submit.providers.kattis"
local utils = require("competitest.utils")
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

---Login to Kattis
---@return string? cookies on success, nil on failure
local function login()
	local login_args = {}
	table.insert(login_args, string.format("-d 'user=%s'", config.username))
	table.insert(login_args, "-d 'script=true'")

	if config.token then
		table.insert(login_args, string.format("-d 'token=%s'", config.token))
	elseif config.password then
		table.insert(login_args, string.format("-d 'password=%s'", config.password))
	end

	local cmd = string.format(
		"curl -sS -c /tmp/kattis_cookies_%s.txt %s '%s'",
		vim.fn.getpid(),
		table.concat(login_args, " "),
		config.loginurl
	)

	local result = vim.fn.system(cmd)
	local exit_code = vim.v.shell_error

	if exit_code ~= 0 then
		return nil
	end

	return "/tmp/kattis_cookies_" .. vim.fn.getpid() .. ".txt"
end

---Submit files to Kattis
---@param files string[] list of file paths
---@param opts competitest.SubmitOptions
---@return competitest.SubmissionResult
function M.submit_multiple(files, opts)
	-- Detect language (always returns something, never nil)
	local language = opts.language or guess_language(files[1])

	-- Detect problem ID
	local problem = guess_problem_id(files[1], opts)
	if not problem then
		return {
			success = false,
			message = "Could not detect problem ID",
		}
	end

	-- Guess mainclass if needed
	local mainclass = opts.mainclass or guess_mainclass(language, files) or ""

	-- Login
	local cookies = login()
	if not cookies then
		return {
			success = false,
			message = "Login failed",
			error = "Check your .kattisrc credentials",
		}
	end

	-- Build multipart form data
	-- Note: Each -F argument must be properly quoted to avoid shell interpretation
	local form_parts = {}
	table.insert(form_parts, "-F 'submit=true'")
	table.insert(form_parts, "-F 'submit_ctr=2'")
	table.insert(form_parts, string.format("-F 'language=%s'", language))
	table.insert(form_parts, string.format("-F 'mainclass=%s'", mainclass))
	table.insert(form_parts, string.format("-F 'problem=%s'", problem))
	table.insert(form_parts, "-F 'tag='")
	table.insert(form_parts, "-F 'script=true'")

	-- Add files (must quote entire -F argument including brackets)
	for _, file in ipairs(files) do
		table.insert(form_parts, string.format("-F 'sub_file[]=@%s'", file))
	end

	local cmd = string.format(
		"curl -sS -b %s %s '%s'",
		cookies,
		table.concat(form_parts, " "),
		config.submissionurl
	)

	local result = vim.fn.system(cmd)
	local exit_code = vim.v.shell_error

	-- Clean up cookies
	vim.fn.delete(cookies)

	if exit_code ~= 0 then
		return {
			success = false,
			message = "Submission request failed",
			error = result,
		}
	end

	-- Parse submission ID from response
	local submission_id = result:match("Submission ID: (%d+)")

	return {
		success = true,
		submission_id = submission_id,
		message = string.format("Submitted %s to problem %s", #files == 1 and "file" or (#files .. " files"), problem),
	}
end

---Submit single file (wrapper around submit_multiple)
---@param bufnr integer
---@param opts competitest.SubmitOptions
---@return competitest.SubmissionResult
function M.submit(bufnr, opts)
	local filepath = vim.api.nvim_buf_get_name(bufnr)
	return M.submit_multiple({ filepath }, opts)
end

---Get submission status
---@param submission_id string
---@return competitest.SubmissionStatus?
function M.get_status(submission_id)
	local url = string.format("%s/%s?json", config.submissionsurl, submission_id)

	-- Login to get cookies
	local cookies = login()
	if not cookies then
		return nil
	end

	local cmd = string.format("curl -sS -b %s '%s'", cookies, url)
	local result = vim.fn.system(cmd)
	local exit_code = vim.v.shell_error

	vim.fn.delete(cookies)

	if exit_code ~= 0 then
		return nil
	end

	-- Parse JSON response
	local ok, status = pcall(vim.json.decode, result)
	if not ok then
		return nil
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

	return {
		status_id = status.status_id,
		status_text = STATUS_MAP[status.status_id] or ("Unknown (" .. status.status_id .. ")"),
		test_cases_done = status.testcase_index or 0,
		test_cases_total = testcase_total,
		test_results = test_results,
		done = status.status_id > 5, -- Running status is 5
	}
end

return M
