---Submit provider system for competitive programming judges
---@module "competitest.submit"
local utils = require("competitest.utils")
local M = {}

---@class competitest.SubmitOptions
---@field problem_id string? explicit problem ID (if not auto-detected)
---@field language string? explicit language (if not auto-detected from filetype)
---@field files string[]? list of file paths to submit (defaults to current buffer)
---@field mainclass string? mainclass for Java/Kotlin/Scala
---@field force boolean? skip confirmation prompt

---@class competitest.SubmissionResult
---@field success boolean whether submission was accepted by the server
---@field submission_id string? submission ID from the judge (if available)
---@field message string human-readable status message
---@field error string? error message if submission failed

---@class competitest.SubmissionStatus
---@field status_id integer numeric status code
---@field status_text string human-readable status
---@field test_cases_done integer? number of test cases completed
---@field test_cases_total integer? total number of test cases
---@field test_results string[]? array of test case results ("AC", "WA", "TLE", etc.)
---@field cpu_time string? execution time
---@field score string? score or percentage
---@field compile_error string? compilation error message if any
---@field done boolean whether judging is complete

---Submit provider interface
---All providers must implement this interface
---@class competitest.SubmitProvider
---@field name string provider name (e.g., "kattis", "codeforces")
---@field supports_multiple_files boolean whether this provider supports multi-file submissions
---@field setup fun(config: table): boolean, string? validate and store provider configuration
---@field can_submit fun(bufnr: integer, opts: competitest.SubmitOptions): boolean, string? check if this provider can handle the submission
---@field submit fun(bufnr: integer, opts: competitest.SubmitOptions): competitest.SubmissionResult perform the submission
---@field submit_multiple fun(files: string[], opts: competitest.SubmitOptions): competitest.SubmissionResult? perform multi-file submission (optional)
---@field get_status fun(submission_id: string): competitest.SubmissionStatus? get status of a submission (optional, for live tracking)

---Registry of all registered submit providers
---@type table<string, competitest.SubmitProvider>
M.providers = {}

---Register a submit provider
---@param provider competitest.SubmitProvider
function M.register_provider(provider)
	if not provider.name then
		error("Provider must have a name")
	end
	if M.providers[provider.name] then
		utils.notify("Submit provider '" .. provider.name .. "' is already registered", "WARN")
		return
	end

	-- Validate required methods
	local required = { "setup", "can_submit", "submit" }
	for _, method in ipairs(required) do
		if type(provider[method]) ~= "function" then
			error("Provider '" .. provider.name .. "' missing required method: " .. method)
		end
	end

	M.providers[provider.name] = provider
end

---Get a provider by name
---@param name string provider name
---@return competitest.SubmitProvider?
function M.get_provider(name)
	return M.providers[name]
end

---List all registered provider names
---@return string[]
function M.list_providers()
	local names = {}
	for name, _ in pairs(M.providers) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

---Auto-load all providers from submit/providers/ directory
---This scans the providers directory and requires each .lua file
function M.load_providers()
	-- For now, we'll manually require known providers
	-- In the future, this could scan the directory dynamically
	local provider_modules = {
		"competitest.submit.providers.kattis",
		-- Add more providers here as they're implemented
		-- "competitest.submit.providers.codeforces",
		-- "competitest.submit.providers.atcoder",
	}

	for _, module_name in ipairs(provider_modules) do
		local ok, provider = pcall(require, module_name)
		if ok and provider then
			-- Provider should self-register in its module
			-- But we can also handle explicit registration here
			if not M.providers[provider.name] then
				M.register_provider(provider)
			end
		end
	end
end

---Submit multiple files using the specified provider
---@param provider_name string? name of provider to use (if nil, will prompt user)
---@param files string[] list of file paths to submit
---@param opts competitest.SubmitOptions? submission options
---@return boolean success
function M.submit_multiple(provider_name, files, opts)
	opts = opts or {}

	-- If no provider specified, prompt user
	if not provider_name then
		local provider_names = M.list_providers()
		if #provider_names == 0 then
			utils.notify("No submit providers registered", "ERROR")
			return false
		end

		if #provider_names == 1 then
			provider_name = provider_names[1]
		else
			vim.ui.select(provider_names, {
				prompt = "Select submit provider:",
			}, function(choice)
				if choice then
					M.submit_multiple(choice, files, opts)
				end
			end)
			return true
		end
	end

	local provider = M.get_provider(provider_name)
	if not provider then
		utils.notify("Submit provider '" .. provider_name .. "' not found", "ERROR")
		return false
	end

	-- Check if provider supports multi-file submissions
	if not provider.supports_multiple_files then
		utils.notify("Provider '" .. provider_name .. "' does not support multi-file submissions", "ERROR")
		return false
	end

	if not provider.submit_multiple then
		utils.notify("Provider '" .. provider_name .. "' does not implement submit_multiple", "ERROR")
		return false
	end

	-- Show status window immediately with "Submitting..." message
	local ui = require("competitest.submit.ui")
	local status_win = ui.show_submission_progress()
	status_win:update("Submitting " .. #files .. " file(s)...")

	-- Perform the submission asynchronously
	provider.submit_multiple(files, opts, function(result)
		if result.success then
			utils.notify("Submitted successfully!" .. (result.submission_id and (" (ID: " .. result.submission_id .. ")") or ""), "INFO")

			-- If provider supports status tracking and we have a submission ID, start tracking
			if provider.get_status and result.submission_id then
				status_win:set_submission_id(result.submission_id)
				ui.start_status_polling(provider, result.submission_id, status_win)
			else
				status_win:close()
			end
		else
			status_win:close()
			utils.notify("Submission failed: " .. result.message, "ERROR")
			if result.error then
				utils.notify(result.error, "ERROR")
			end
		end
	end)

	return true -- async operation started
end

---Submit a solution using the specified provider
---@param provider_name string? name of provider to use (if nil, will prompt user)
---@param bufnr integer buffer number to submit
---@param opts competitest.SubmitOptions? submission options
---@return boolean success
function M.submit(provider_name, bufnr, opts)
	opts = opts or {}

	-- If no provider specified, prompt user
	if not provider_name then
		local provider_names = M.list_providers()
		if #provider_names == 0 then
			utils.notify("No submit providers registered", "ERROR")
			return false
		end

		if #provider_names == 1 then
			-- Only one provider, use it
			provider_name = provider_names[1]
		else
			-- Multiple providers, ask user
			vim.ui.select(provider_names, {
				prompt = "Select submit provider:",
			}, function(choice)
				if choice then
					M.submit(choice, bufnr, opts)
				end
			end)
			return true -- async, actual result will come later
		end
	end

	local provider = M.get_provider(provider_name)
	if not provider then
		utils.notify("Submit provider '" .. provider_name .. "' not found", "ERROR")
		return false
	end

	-- Check if provider can handle this submission
	local can_submit, reason = provider.can_submit(bufnr, opts)
	if not can_submit then
		utils.notify("Cannot submit: " .. (reason or "unknown error"), "ERROR")
		return false
	end

	-- Show status window immediately with "Submitting..." message
	local ui = require("competitest.submit.ui")
	local status_win = ui.show_submission_progress()
	status_win:update("Submitting...")

	-- Perform the submission asynchronously
	provider.submit(bufnr, opts, function(result)
		if result.success then
			utils.notify("Submitted successfully!" .. (result.submission_id and (" (ID: " .. result.submission_id .. ")") or ""), "INFO")

			-- If provider supports status tracking and we have a submission ID, start tracking
			if provider.get_status and result.submission_id then
				status_win:set_submission_id(result.submission_id)
				ui.start_status_polling(provider, result.submission_id, status_win)
			else
				status_win:close()
			end
		else
			status_win:close()
			utils.notify("Submission failed: " .. result.message, "ERROR")
			if result.error then
				utils.notify(result.error, "ERROR")
			end
		end
	end)

	return true -- async operation started
end

-- Load all providers when module is first required
M.load_providers()

return M
