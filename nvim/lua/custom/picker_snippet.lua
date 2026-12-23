local M = { max_line_length = 4096 }
local strwidth = vim.api.nvim_strwidth

-- Both pickers leave a cell of padding at the right edge.
function M.location(item)
  local row = item.pos and item.pos[1]
  if not row or row <= 0 then
    return nil, 1
  end
  local label = (" %4d "):format(row)
  return label, #label
end

-- Centering a buffer line leaves its tail off-screen when the wrapped
-- line alone is taller than the whole preview. Scroll within that line.
---@param ctx snacks.picker.preview.ctx
function M.reveal(ctx)
  if not ctx.win or not ctx.item.pos or not vim.wo[ctx.win].wrap then
    return
  end
  vim.api.nvim_win_call(ctx.win, function()
    local info = vim.fn.getwininfo(ctx.win)[1]
    local width = math.max(1, info.width - info.textoff)
    local row = math.floor((vim.fn.virtcol(".") - 1) / width)
    if row >= info.height - 1 then
      vim.fn.winrestview({ topline = vim.fn.line("."), skipcol = (row - math.floor(info.height / 2)) * width })
    end
  end)
end

-- Keep byte offsets into the source line while budgeting in display cells.
-- %S clips at character boundaries, including for double-width characters.
local function excerpt(text, width, positions, item)
  local hit, last = positions[1], positions[#positions]
  -- A filename-only filter should still show the call site on a long line.
  if not hit and item and item.pos and item.pos[2] then
    hit = item.pos[2] + 1
    last = item.end_pos and item.end_pos[1] == item.pos[1] and item.end_pos[2] or hit
  end
  local first = math.min(text:find("%S") or 1, hit or math.huge)
  local body = text:sub(first)
  if strwidth(body) <= width then
    return first, "", body, ""
  end

  local left, right = "", "…"
  if hit and hit <= #text then
    if #positions > 0 and strwidth(text:sub(hit, last)) > width - 2 then
      -- Widely separated matches: keep the first complete run in view.
      last = hit
      for _, pos in ipairs(positions) do
        if pos > last + 1 then
          break
        end
        last = pos
      end
    end
    local span = strwidth(text:sub(hit, last))
    -- Keep room after a call for its arguments, especially when several
    -- references to the same symbol differ only in the argument list.
    local context = math.max(0, math.min(8, math.floor((width - span - 2) / 2)))
    if strwidth(text:sub(first, last)) + context >= width then
      left = hit > first and span < width and "…" or ""
      width = width - strwidth(left)
      local before = math.max(0, width - strwidth(text:sub(hit)), math.floor((width - span - 1) / 2))
      local suffix = vim.fn.printf("%.*S", before, vim.fn.reverse(text:sub(first, hit - 1)))
      first = hit - #suffix
      body = text:sub(first)
      if strwidth(body) <= width then
        return first, left, body, ""
      end
      if span >= width then
        right = ""
      end
    end
  end
  return first, left, vim.fn.printf("%.*S", width - strwidth(right), body), right
end

---@param ret snacks.picker.Highlight[]
---@param text string
---@param width number
---@param positions number[] Sorted 1-based byte indices in the original line.
---@param hl string
---@param item? snacks.picker.Item Fallback location when only the path matched.
function M.append(ret, text, width, positions, hl, item)
  if width < 1 then
    return
  end
  -- One byte per tab preserves the search offsets without variable tab stops.
  local first, left, body, right = excerpt(text:gsub("[\t\r\n]", " "), width, positions, item)
  local offset = (#ret > 0 and Snacks.picker.highlight.offset(ret) or 0) + #left
  ret[#ret + 1] = { left .. body .. right, hl }

  local mark
  for _, pos in ipairs(positions) do
    if pos >= first + #body then
      break
    end
    if pos >= first then
      local col = offset + pos - first
      if not mark or col > mark.end_col then
        -- The underlying Snacks text chunks use Neovim's default priority of 4096.
        mark = { col = col, end_col = col + 1, hl_group = "SnacksPickerSearch", priority = 4097 }
        ret[#ret + 1] = mark
      else
        mark.end_col = col + 1
      end
    end
  end
end

return M
