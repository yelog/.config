local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)

local method = "textDocument/publishDiagnostics"
local original = vim.lsp.handlers[method]
local client = { name = "lazydb", handlers = {}, offset_encoding = "utf-16" }
local other = { name = "other", handlers = {} }
local attach = require("custom.lazydb_diagnostics").attach
attach(other)
attach(client)
local publish = assert(client.handlers[method])
attach(client)
assert(client.handlers[method] == publish, "one handler per shared client")
assert(not other.handlers[method] and vim.lsp.handlers[method] == original, "only change LazyDB")

local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".sql")
vim.bo[buf].filetype = "sql"
local function diagnostic(line, col, word)
  return {
    source = "lazydb",
    code = "sql-parser",
    message = "sql parser error: Expected: an SQL statement, found: " .. (word or "DO") .. " at Line: 1, Column: 1",
    range = { start = { line = line, character = col }, ["end"] = { line = line, character = col + 1 } },
  }
end

local function check(text, diagnostics, count)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  publish(nil, { uri = vim.uri_from_bufnr(buf), diagnostics = diagnostics }, { client_id = 42 })
  local result = vim.diagnostic.get(buf)
  assert(#result == count, text .. "\n" .. vim.inspect(result))
  return result
end

local block = [=[BEGIN;
LOCK TABLE demo IN SHARE ROW EXCLUSIVE MODE;

DO $seed$
DECLARE html text := $body$<div>测试; OK</div>$body$;
BEGIN
  PERFORM html;
END;
$seed$;
COMMIT;]=]
local first = diagnostic(0, 0)
check("DO xyz;", { first }, 1)
check(block, { diagnostic(3, 0) }, 0) -- also clears the previous error
check("DO $$ BEGIN NULL; END $$", { first }, 0)
check("DO LANGUAGE plpgsql $a1$ BEGIN NULL; END; $a1$;", { first }, 0)
check("DO $$ BEGIN NULL; END; $$ LANGUAGE plpgsql;", { first }, 0)
check("DO $seed$ BEGIN NULL; END; $Seed$;", { first }, 1)
check("DO $$ BEGIN NULL; END; $$ garbage;", { first }, 1)
check("DO LANGUAGE plpgsql $$ BEGIN NULL; END; $$ LANGUAGE plpgsql;", { first }, 1)
check("DO $9$ BEGIN NULL; END; $9$;", { first }, 1)
check("DO $$ BEGIN NULL; END; $$;", { diagnostic(0, 1) }, 1)

local prefix = "SELECT '中文😀'; "
local lower = diagnostic(0, vim.str_utfindex(prefix, "utf-16"), "do")
local invalid = diagnostic(1, 0, "SELEC")
local mixed = check(prefix .. "do $$ BEGIN NULL; END; $$;\nSELEC 1;", { lower, invalid }, 1)
assert(mixed[1].message == invalid.message and mixed[1].lnum == 1)

local tokenizer = vim.tbl_extend("force", first, { code = "sql-tokenizer" })
local foreign = vim.tbl_extend("force", first, { source = "other" })
local sql = "DO $$ BEGIN NULL; END; $$;"
check(sql .. "\n" .. sql, { first, diagnostic(1, 0) }, 0)
check(sql, { first, tokenizer, foreign }, 2)
vim.bo[buf].filetype = "xml"
check(sql, { first }, 1)
check(sql, {}, 0)

print("lazydb-diagnostics-tests: ok")
