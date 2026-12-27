-- What the commands of venule-test do. Each language has a table that says how its tests are found,
-- which command runs them and how to read what that prints.
local my = {}

-- The last run, for "again".
local last
-- The number of the run that goes on.
local going

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function count(n, one) return n .. " " .. one .. (n == 1 and "" or "s") end
local function indent(line) return #line:match("^%s*") end
local function lines(s) return ((s or ""):gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") end
local function first(s) return trim(s):match("^[^\n]*") end
local function dir_of(path) return path:match("^(.*)/") end
local function add(list, x) list[#list + 1] = x end

-- Goes up from the cursor through the blocks around it, the innermost first. `f` gets the row and
-- the line that opens each of them, and ends the search by returning something.
local function around(file, row, f)
  local limit
  for r = row, 1, -1 do
    local line = file:line(r) or ""
    if line:match("%S") and (not limit or indent(line) < limit) then
      local found = f(r, line)
      if found then return found end
      -- A closing bracket belongs to the block it closes.
      limit = indent(line) + (not limit and line:match("^%s*}") and 1 or 0)
    end
  end
end

-- A result is { total, skipped, failed = { { name, path, row, col, message, more } }, other }.
local function new_result() return { total = 0, skipped = 0, failed = {}, other = {} } end

-- JavaScript and TypeScript ----------------------------------------------------

local js = {}

function js.is_test(file) return file.path:match("[%.%-_]test%.[%w]+$") or file.path:match("[%.%-_]spec%.[%w]+$") or file.path:match("__tests__/") end

-- Vitest or Jest, from this project or from a folder above it.
function js.runner()
  for _, name in ipairs({ "vitest", "jest" }) do
    if ven.exists("node_modules/.bin/" .. name) then return { "node_modules/.bin/" .. name }, name end
  end
  local package = ven.json(ven.read("package.json") or "") or {}
  for _, name in ipairs({ "vitest", "jest" }) do
    local named = (package.devDependencies or {})[name] or (package.dependencies or {})[name]
    for _, script in pairs(package.scripts or {}) do named = named or tostring(script):find(name, 1, true) end
    if named then return { "npx", "--no-install", name }, name end
  end
  return nil, "There is no Vitest or Jest in this project"
end

local function js_command(args)
  local command, name = js.runner()
  if not command then return nil, name end
  if name == "vitest" then
    -- Newer versions write the report to a file unless they are told where to.
    for _, a in ipairs({ "run", "--reporter=json", "--outputFile=/dev/stdout" }) do add(command, a) end
  else
    add(command, "--json")
  end
  if args.pattern then add(command, "-t") add(command, args.pattern) end
  if args.path then
    if name == "jest" then add(command, "--runTestsByPath") end
    add(command, args.path)
  end
  return command
end

-- The title of a test as a regular expression. What each() and `${}` fill in can be anything.
local function title_pattern(title, quote, each)
  local out = title:gsub("\\(['\"`])", "%1")
  if quote == "`" then out = out:gsub("%${[^}]*}", "\1") end
  if each then out = out:gsub("%%[%w#]", "\1"):gsub("%$[%w_%.#]+", "\1") end
  return (out:gsub("[%^%$%(%)%.%[%]%*%+%?{}|\\]", "\\%0"):gsub("\1", ".*"))
end

-- The title that follows column `at` of row `r`, maybe some rows below when each() has a table.
local function js_title(file, r, at, each)
  local text = {}
  for i = r, math.min(r + (each and 40 or 2), file:rows()) do add(text, file:line(i)) end
  local rest = table.concat(text, "\n"):sub(at)
  local open = each and "[%)`]%s*%(%s*(['\"`])()" or "^%s*%(%s*(['\"`])()"
  local _, _, quote, from = rest:find(open)
  if not quote then return end
  local i = from
  while i <= #rest and rest:sub(i, i) ~= quote do i = i + (rest:sub(i, i) == "\\" and 2 or 1) end
  return rest:sub(from, i - 1), quote
end

function js.here(file, row)
  for r = row, 1, -1 do
    local line = file:line(r) or ""
    local word, more, at = line:match("^%s*(%a+)([%.%a]*)()")
    local group = word == "describe" and r == row
    if word == "it" or word == "test" or group then
      local each = more:find("%.each") or more:find("%.for")
      local title, quote = js_title(file, r, at, each)
      if title then
        local pattern = title_pattern(title, quote, each)
        return title, { path = file.path, pattern = group and "(^| )" .. pattern .. " " or "(^| )" .. pattern .. "$" }, r
      end
    end
  end
end

function js.file(file) return { path = file.path } end
js.command = js_command

-- The first place in the trace that is in the test file, or else the first one in the project.
local function js_place(trace, test_file)
  local best
  for path, row, col in trace:gmatch("([^%s%(]+):(%d+):(%d+)") do
    path = path:gsub("^file://", "")
    if not path:find("node_modules/", 1, true) and not path:find("^node:") and path:find("%.%a+$") then
      local place = { path = path, row = tonumber(row), col = tonumber(col) }
      if path == test_file then return place end
      best = best or place
    end
  end
  return best or { path = test_file, row = 1 }
end

function js.read(result)
  local out = new_result()
  local report = ven.json(result.out:match("{.*}") or "")
  if not report or not report.testResults then
    for line in lines(result.out .. "\n" .. result.err) do add(out.other, line) end
    return out
  end
  for _, file in ipairs(report.testResults) do
    local tests = file.assertionResults or {}
    for _, t in ipairs(tests) do
      if t.status == "passed" or t.status == "failed" then out.total = out.total + 1 end
      -- With one test chosen the others count as skipped, which says nothing.
      if t.status == "pending" or t.status == "todo" or t.status == "skipped" then out.skipped = out.skipped + 1 end
      if t.status == "failed" then
        local text = table.concat(t.failureMessages or {}, "\n")
        local message = trim(text:gsub("\n%s+at .*", ""))
        local place = js_place(text, file.name)
        place.name, place.message, place.more = t.fullName or t.title, message, {}
        for line in lines(text) do if line:match("^%s+at .*:%d+") and not line:find("node_modules/", 1, true) then add(place.more, trim(line)) end end
        add(out.failed, place)
      end
    end
    if file.status == "failed" and #tests == 0 then
      local message = trim((file.message or ""):gsub("^%s*● Test suite failed to run%s*", ""))
      local place = js_place(message, file.name)
      place.name, place.message, place.broken = file.name:match("[^/]*$"), message, true
      add(out.failed, place)
    end
  end
  return out
end

-- Python -----------------------------------------------------------------------

local py = {}

function py.is_test(file) return file.path:match("test_[^/]*%.py$") or file.path:match("_test%.py$") end

function py.command(args)
  local command = { "pytest" }
  for _, dir in ipairs({ ".venv", "venv" }) do
    if ven.exists(dir .. "/bin/pytest") then command = { dir .. "/bin/pytest" } break end
  end
  for _, a in ipairs({ "-q", "--tb=short", "--color=no" }) do add(command, a) end
  if args.path then add(command, args.path) end
  return command
end

function py.here(file, row)
  while (file:line(row) or ""):match("^%s*@") do row = row + 1 end
  local name, at
  around(file, row, function(r, line)
    local class = line:match("^%s*class%s+([%w_]+)")
    local test = line:match("^%s*def%s+(test[%w_]*)") or line:match("^%s*async%s+def%s+(test[%w_]*)")
    if class and (name or (r == row and class:match("^Test"))) then name, at = class .. (name and "::" .. name or ""), at or r end
    -- A function inside of a test belongs to it.
    if test then name, at = test, r end
  end)
  if name then return name:gsub("::", "."), { path = file.path .. "::" .. name }, at end
end

function py.file(file) return { path = file.path } end

function py.read(result)
  local out = new_result()
  local now, summary
  local function done()
    if now then
      now.message = trim(table.concat(now.said, "\n"))
      if now.message == "" then now.message = "Failed" end
      add(out.failed, now)
    end
    now = nil
  end
  for line in lines(result.out) do
    local title = line:match("^___* (.-) __*_$")
    if title then
      done()
      now = { name = title, said = {}, more = {} }
      local broken = title:match("^ERROR collecting (.+)")
      if broken then now.name, now.path, now.row, now.broken = broken, broken, 1, true end
    elseif line:match("^===* .* ===*$") or line:match("^!!!* ") then
      done()
    elseif now then
      local path, row = line:match("^([^%s:]+%.py):(%d+): ")
      if not path then path, row = line:match("^E%s+File \"(.-)\", line (%d+)") end
      -- The trace begins in the test. Its last line in that file is the closest to the failure.
      if path and (not now.path or path == now.path or path:sub(-#now.path - 1) == "/" .. now.path) then now.path, now.row = path, tonumber(row) end
      local said = line:match("^E%s+(.*)")
      if said then add(now.said, said) elseif line:match("%S") then add(now.more, line) end
    end
    if line:match(" in [%d%.]+s") and line:match("%d+ %a+") then summary = line end
  end
  done()
  for n, what in (summary or ""):gsub(" in [%d%.]+s.*", ""):gmatch("(%d+) (%a+)") do
    if what == "passed" or what == "failed" or what == "xfailed" or what == "xpassed" then out.total = out.total + n end
    if what == "skipped" then out.skipped = tonumber(n) end
  end
  if #out.failed == 0 and (out.total == 0 or result.code ~= 0) then for line in lines(result.out .. "\n" .. result.err) do add(out.other, line) end end
  return out
end

-- Go ---------------------------------------------------------------------------

local go = {}

function go.is_test(file) return file.path:match("_test%.go$") end

function go.command(args)
  local command = { "go", "test", "-json" }
  if args.pattern then add(command, "-run") add(command, args.pattern) end
  add(command, args.dir or "./...")
  return command
end

local function go_dir(file) local dir = dir_of(file.path) return dir and "./" .. dir or "." end

-- The name of a test in a line, and whether it is a method of a suite.
local function go_test(line)
  local name = line:match("^func (Test[%w_]*)%(") or line:match("^func (Example[%w_]*)%(") or line:match("^func (Fuzz[%w_]*)%(")
  if name then return name end
  return line:match("^func %b() (Test[%w_]*)%("), true
end

function go.here(file, row)
  while (file:line(row) or ""):match("^//") do row = row + 1 end
  for r = row, 1, -1 do
    local line = file:line(r) or ""
    if line:match("^func ") then
      local name, method = go_test(line)
      if not name then return end
      return name, { dir = go_dir(file), pattern = (method and "/" or "") .. "^" .. name .. "$" }, r
    end
    -- Below the end of a function the cursor is in none.
    if r < row and line:match("^}") then return end
  end
end

function go.file(file)
  local names = {}
  for line in lines(file:text()) do
    local name, method = go_test(line)
    if name and not method then add(names, name) end
  end
  if #names == 0 then return nil, "There are no tests in this file" end
  return { dir = go_dir(file), pattern = "^(" .. table.concat(names, "|") .. ")$" }
end

local function go_errors(line, out, seen)
  local path, row, col, message = line:match("^([^%s:]+%.go):(%d+):(%d+): (.+)")
  if not path then return end
  path = path:gsub("^%./", "")
  if seen[path .. row] then return true end
  seen[path .. row] = true
  add(out.failed, { name = path:match("[^/]*$"), path = path, row = tonumber(row), col = tonumber(col), message = message, broken = true })
  return true
end

function go.read(result)
  local out, tests, order, seen = new_result(), {}, {}, {}
  local module = (ven.read("go.mod") or ""):match("module%s+(%S+)") or ""
  for line in lines(result.out) do
    local e = line:sub(1, 1) == "{" and ven.json(line)
    if not e then
      if line:match("%S") then add(out.other, line) end
    elseif e.Test then
      local key = (e.Package or "") .. " " .. e.Test
      local t = tests[key]
      if not t then
        t = { name = e.Test, dir = (e.Package or ""):sub(#module + 2), text = {} }
        tests[key] = t
        add(order, t)
        local parent = tests[key:match("^(.*)/[^/]*$") or ""]
        if parent then parent.parent = true end
      end
      if e.Action == "output" then
        if not e.Output:match("^=== ") and not e.Output:match("^%s*%-%-%- ") then add(t.text, (e.Output:gsub("\n$", ""))) end
      elseif e.Action == "pass" or e.Action == "fail" or e.Action == "skip" then
        t.action = e.Action
      end
    elseif e.Action == "build-output" then
      if not go_errors(e.Output, out, seen) then add(out.other, (e.Output:gsub("\n$", ""))) end
    elseif e.Action == "output" and not e.Output:match("^ok%s") and not e.Output:match("^FAIL") and not e.Output:match("^PASS") and not e.Output:match("^%?") then
      add(out.other, (e.Output:gsub("\n$", "")))
    end
  end
  for line in lines(result.err) do if line:match("%S") and not go_errors(line, out, seen) then add(out.other, line) end end
  for _, t in ipairs(order) do
    if not t.parent and t.action == "skip" then out.skipped = out.skipped + 1 end
    if not t.parent and (t.action == "pass" or t.action == "fail") then out.total = out.total + 1 end
    if t.action == "fail" then
      local text = table.concat(t.text, "\n")
      local prefix = t.dir == "" and "" or t.dir .. "/"
      local found = false
      -- A test goes on after t.Error, so it can fail in several places.
      for i, line in ipairs(t.text) do
        local path, row, message = line:match("^%s+([^%s/:]+%.go):(%d+): ?(.*)")
        if path then
          if trim(message) == "" then message = text:match("\n%s*Error:%s*([^\n]+)") or trim(t.text[i + 1] or "") end
          add(out.failed, { name = t.name, path = prefix .. path, row = tonumber(row), message = trim(message), more = found and {} or t.text, again = found })
          found = true
        end
      end
      local panic = text:match("panic: ([^\n]*)")
      if panic and not found then
        for path, row in text:gmatch("\n\t(/[^\n]-%.go):(%d+)") do
          if not path:find("/src/runtime/", 1, true) and not path:find("/src/testing/", 1, true) then
            add(out.failed, { name = t.name, path = path, row = tonumber(row), message = "panic: " .. panic:gsub(" %[recovered.*", ""), more = t.text })
            found = true
            break
          end
        end
      end
      if not found and not t.parent then add(out.failed, { name = t.name, message = first(text) ~= "" and first(text) or "Failed", more = t.text }) end
    end
  end
  return out
end

-- Rust -------------------------------------------------------------------------

local rs = {}

function rs.is_test(file) return file.path:match("^tests/") or file:text():find("#%[[^%]\n]*test") end

function rs.command(args)
  local command = { "cargo", "test", "--color", "never", "--message-format", "short", "--no-fail-fast" }
  if args.target then add(command, args.target[1]) add(command, args.target[2]) end
  if args.name then
    if args.exact then add(command, "--") add(command, "--exact") end
    add(command, args.name)
  end
  return command
end

-- The part of the package a file belongs to, and the path of its module there.
local function rs_module(path)
  local own = path:match("^tests/([^/]+)%.rs$") or path:match("^tests/([^/]+)/main%.rs$")
  if own then return { "--test", own }, "" end
  own = path:match("^src/bin/([^/]+)%.rs$")
  if own then return { "--bin", own }, "" end
  local module = (path:match("^src/(.*)%.rs$") or ""):gsub("/mod$", "")
  if module == "lib" or module == "main" then module = "" end
  return nil, (module:gsub("/", "::"))
end

function rs.here(file, row)
  while (file:line(row) or ""):match("^%s*[#/]") do row = row + 1 end
  local name, at
  around(file, row, function(r, line)
    local module = line:match("^%s*mod%s+([%w_]+)%s*{") or line:match("^%s*pub[^m]*mod%s+([%w_]+)%s*{")
    if module and name then name = module .. "::" .. name end
    local own = line:match("%f[%w]fn%s+([%w_]+)")
    if own then
      name, at = nil, nil
      for above = r - 1, math.max(r - 12, 1), -1 do
        local note = file:line(above) or ""
        if not note:match("^%s*[#/]") then break end
        if note:match("^%s*#%[[^%]]*test") then name, at = own, r end
      end
    end
  end)
  if not name then return end
  local target, module = rs_module(file.path)
  if module ~= "" then name = module .. "::" .. name end
  return name, { name = name, target = target, exact = true }, at
end

function rs.file(file)
  local target, module = rs_module(file.path)
  return { target = target, name = module ~= "" and module .. "::" or nil }
end

-- Cargo gives paths from the workspace, which can be a folder above this package.
local function rs_path(path)
  local at = path
  while at do
    if ven.exists(at) then return at end
    at = at:match("^[^/]+/(.+)")
  end
end

function rs.read(result)
  local out, now, message = new_result(), nil, nil
  local failed = {}
  for line in lines(result.out) do
    local name, how = line:match("^test (.-) %.%.%. (%a+)")
    if name then
      name = name:gsub(" %- should panic$", "")
      if how == "ignored" then out.skipped = out.skipped + 1 else out.total = out.total + 1 end
      if how == "FAILED" then failed[name] = { name = name, message = "Failed", more = {} } add(out.failed, failed[name]) end
    end
    local title = line:match("^%-%-%-%- (.-) stdout %-%-%-%-$")
    if title then now, message = failed[title:gsub(" %- should panic$", "")], nil
    elseif line == "failures:" or line:match("^test result:") then now = nil
    elseif now then
      local path, row, col = line:match("panicked at ([^':]+):(%d+):(%d+):$")
      local old
      if not path then old, path, row, col = line:match("panicked at '(.*)', ([^:]+):(%d+):(%d+)$") end
      if path and not now.row then
        now.path, now.row, now.col = rs_path(path), tonumber(row), tonumber(col)
        message = {}
        if old then now.message, message = old, nil end
      elseif message and (line:match("^note:") or line == "") then
        if #message > 0 then now.message = table.concat(message, "\n") end
        message = nil
      elseif message then add(message, line)
      elseif not now.row and line:match("^Error: ") then now.message = line end
      if line:match("%S") and not line:match("^note:") then add(now.more, line) end
    end
  end
  for line in lines(result.err) do
    local path, row, col, text = line:match("^([^%s:]+%.rs):(%d+):(%d+): error[^:]*: (.*)")
    if path then
      add(out.failed, { name = path:match("[^/]*$"), path = rs_path(path), row = tonumber(row), col = tonumber(col), message = text, broken = true })
    elseif line:match("^error") and not line:match("^error: test failed") and not line:match("^error: %d+ target") then add(out.other, line) end
  end
  return out
end

-- Running ----------------------------------------------------------------------

local kinds = { py = py, go = go, rs = rs }
local function kind_of(file) return kinds[file.path:match("%.(%a+)$") or ""] or js end

local function show(run, result)
  if result.code == -1 then return ven.say(first(result.err) ~= "" and first(result.err) or "The run was stopped", "bad") end
  local out = run.kind.read(result)
  local problems, report, failed, broken = {}, {}, 0, 0
  for _, f in ipairs(out.failed) do
    if f.broken then broken = broken + 1 elseif not f.again then failed = failed + 1 end
    -- Without a place the test itself is the best one.
    local path, row = f.path or run.path, f.row or run.row or 1
    if path then add(problems, { path = path, row = row, col = f.path and f.col, end_col = f.path and f.col and f.col + 1, message = f.broken and f.message or f.name .. ": " .. f.message }) end
    if not f.again then
      add(report, "✗  " .. f.name)
      for line in lines(f.message) do add(report, "     " .. line) end
      for _, line in ipairs(f.more or {}) do if not f.message:find(trim(line), 1, true) then add(report, "     " .. line) end end
      add(report, "")
    end
  end
  for _, line in ipairs(out.other) do add(report, line) end
  ven.problems("tests", problems)

  if failed > 0 then
    ven.panel("Tests", report, "keep")
    ven.say(failed .. " of " .. count(out.total, "test") .. " failed. ]d goes there, Space o shows more", "bad")
  elseif broken > 0 then
    ven.panel("Tests", report, "keep")
    ven.say(count(broken, "error") .. " before the tests could run. ]d goes there, Space o shows more", "bad")
  elseif out.total == 0 or result.code ~= 0 then
    if trim(table.concat(report, "\n")) == "" then report = { out.total == 0 and "No test fits, or all of them are skipped." or "The run ended with code " .. result.code .. "." } end
    ven.panel("Tests", report)
    ven.say(out.total == 0 and "No tests ran" or "The tests passed, but the run ended with an error", "bad")
  else
    ven.panel("Tests", #report > 0 and report or { count(out.total, "test") .. " passed" }, "keep")
    ven.say(count(out.total, "test") .. " passed" .. (out.skipped > 0 and not run.one and ", " .. out.skipped .. " skipped" or ""), "good")
  end
end

local function start(run)
  local command, wrong = run.kind.command(run.args)
  if not command then return ven.say(wrong, "bad") end
  last = run
  ven.say("Running " .. run.what .. "…")
  -- So that a formatter does not wait for the tests.
  command.beside = true
  -- Only the newest run counts. One that still goes on is stopped.
  if going then ven.stop(going) end
  local mine
  mine = ven.run(command, function(result)
    if going ~= mine then return end
    going = nil
    show(run, result)
  end)
  going = mine
end

function my.test_here(file)
  local kind = kind_of(file)
  local name, args, row = kind.here(file, file:cursor().row)
  if not name then return ven.say("The cursor is in no test. Space a T runs the whole file") end
  start({ kind = kind, what = name, args = args, one = true, path = file.path, row = row })
end

function my.test_file(file)
  local kind = kind_of(file)
  if not kind.is_test(file) then return ven.say("There are no tests in this file") end
  local args, wrong = kind.file(file)
  if not args then return ven.say(wrong) end
  start({ kind = kind, what = file.path, args = args, path = file.path })
end

function my.test_all(file) start({ kind = kind_of(file), what = "all tests", args = {} }) end

function my.test_again()
  if not last then return ven.say("No test has run yet") end
  start(last)
end

return my
