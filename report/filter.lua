-- Pandoc Lua filter for the Tidewater Finance audit report (LaTeX output).
-- Turns findings into styled boxes, severity words into badges, tables into tabularray tables,
-- source references into GitHub permalinks, and inserts page breaks before major sections.

local REPO_URL = "https://github.com/d4rk-source/Walkthrough-of-auditing-a-custom-ERC-4626-vault"
local LINK_COMMIT = "99ee91cf04fe06ed83cca920b5deaf0421580357" -- line references in the report point here
local CODE_DIR = "ERC-4626-vault-completely-AI-made/"

local SEVERITY = {
  Critical = "sevcritical", High = "sevhigh", Medium = "sevmedium", Low = "sevlow",
  Info = "sevinfo", Informational = "sevinfo", Gas = "sevgas", ["Gas Optimizations"] = "sevgas",
}
local RATING = { Strong = "ratestrong", Satisfactory = "ratesatisfactory", Moderate = "ratemoderate", Weak = "rateweak" }
local ID_COLOUR = { l = "sevlow", i = "sevinfo", g = "sevgas", m = "sevmedium", h = "sevhigh", c = "sevcritical" }
local NEWPAGE = {
  ["4-protocol-summary"] = true, ["7-executive-summary"] = true, ["8-findings"] = true, ["9-appendices"] = true,
  ["82-informational"] = true, ["83-gas-optimizations"] = true,
}

local stringify = pandoc.utils.stringify

local function from(list, i)
  local out = pandoc.List()
  for k = i, #list do out:insert(list[k]) end
  return out
end

local TEX_ESCAPE = {
  ["\\"] = "\\textbackslash{}", ["{"] = "\\{", ["}"] = "\\}", ["$"] = "\\$", ["&"] = "\\&",
  ["#"] = "\\#", ["^"] = "\\textasciicircum{}", ["_"] = "\\_", ["%"] = "\\%", ["~"] = "\\textasciitilde{}",
}
local BREAK_AFTER = { ["_"] = true, ["."] = true, ["/"] = true, ["("] = true, [","] = true, [":"] = true, ["="] = true }

local function code_inline(el)
  local out = {}
  for _, cp in utf8.codes(el.text) do
    local ch = utf8.char(cp)
    table.insert(out, TEX_ESCAPE[ch] or ch)
    if BREAK_AFTER[ch] then table.insert(out, "\\allowbreak{}") end
  end
  return pandoc.RawInline("latex", "\\texttt{" .. table.concat(out) .. "}")
end

local function latex(inlines)
  local doc = pandoc.Pandoc({ pandoc.Plain(inlines) }):walk({ Code = code_inline })
  return (pandoc.write(doc, "latex"):gsub("%s+$", ""))
end

local function blocks_latex(blocks)
  return (pandoc.write(pandoc.Pandoc(blocks):walk({ Code = code_inline }), "latex"):gsub("%s+$", ""))
end

local function pill(text)
  if SEVERITY[text] then return "\\pill{" .. SEVERITY[text] .. "}{" .. text .. "}" end
  if RATING[text] then return "\\pill{" .. RATING[text] .. "}{" .. text .. "}" end
  if text == "Open" then return "\\statuspill{Open}" end
  return nil
end

local function Link(el)
  if el.target:sub(1, #CODE_DIR) == CODE_DIR then
    el.target = REPO_URL .. "/blob/" .. LINK_COMMIT .. "/" .. el.target
  end
  return el
end

local function HorizontalRule()
  return {}
end

local function Header(el)
  -- Findings: "[L-01] Title" (level 4 in the markdown, 3 after the heading shift).
  local id = el.identifier
  local colour = ID_COLOUR[id:sub(1, 1)]
  if (el.level == 3 or el.level == 4) and colour and id:match("^%a%-%d") then
    local inlines = el.content
    local fid
    if inlines[1] and inlines[1].t == "Str" then
      fid = inlines[1].text:match("^%[(%u%-%d+)%]$")
    end
    if fid then
      inlines = from(inlines, 3)
      local plain = stringify(inlines):gsub("[\\{}$&#^_%%~]", "")
      return pandoc.RawBlock("latex", string.format("\\finding{%s}{%s}{%s}{%s}{%s}", colour, fid, latex(inlines), id, plain))
    end
  end
  if NEWPAGE[id] then
    return { pandoc.RawBlock("latex", "\\clearpage"), el }
  end
  return el
end

-- Split a paragraph's inlines at the first Strong whose text starts with `label`.
local function after_strong(inlines, label)
  for i, x in ipairs(inlines) do
    if x.t == "Strong" and stringify(x):sub(1, #label) == label then
      return from(inlines, i + 1)
    end
  end
  return nil
end

local function trim_inlines(inlines)
  inlines = pandoc.List(inlines)
  while #inlines > 0 and (inlines[1].t == "Space" or inlines[1].t == "SoftBreak") do inlines:remove(1) end
  while #inlines > 0 and (inlines[#inlines].t == "Space" or inlines[#inlines].t == "SoftBreak") do inlines:remove() end
  return inlines
end

local function Para(el)
  local first = el.content[1]
  if not first or first.t ~= "Strong" then return nil end
  local label = stringify(first)

  if label == "Severity:" then
    -- **Severity:** Low (Impact: Low, Likelihood: Medium) · **Status:** Open
    -- **Location:** [...](...), ...
    local text = stringify(el.content)
    local sev = text:match("^Severity:%s*(%a+)")
    local details = text:match("^Severity:%s*%a+%s*%((.-)%)") or ""
    local status = text:match("Status:%s*(%a+)") or "Open"
    local loc = after_strong(el.content, "Location:")
    local badge = pill(sev) or sev
    if details ~= "" then
      badge = badge .. "\\hspace{2mm}{\\color{muted}" .. details:gsub(", ", " · ") .. "}"
    end
    local loc_tex = loc and latex(trim_inlines(loc)) or ""
    return pandoc.RawBlock("latex", string.format("\\findingmeta{Severity}{%s}{%s}{%s}", badge, status, loc_tex))
  end

  if label == "Location:" then -- gas findings
    local loc = after_strong(el.content, "Location:")
    return pandoc.RawBlock("latex", string.format("\\findingmeta{Type}{\\pill{sevgas}{Gas}}{Open}{%s}", latex(trim_inlines(loc))))
  end
  return nil
end

-- Tables -> tabularray longtblr
local function cell_text(cell)
  return stringify(cell.contents)
end

local function cell_latex(cell)
  local text = cell_text(cell)
  local p = pill(text)
  if p then return p end
  return blocks_latex(cell.contents)
end

local function Table(tbl)
  local head_rows = tbl.head.rows
  local body_rows = {}
  for _, b in ipairs(tbl.bodies) do
    for _, r in ipairs(b.body) do table.insert(body_rows, r) end
  end
  local ncols = #tbl.colspecs

  local header_empty = true
  for _, r in ipairs(head_rows) do
    for _, c in ipairs(r.cells) do
      if cell_text(c) ~= "" then header_empty = false end
    end
  end
  local is_matrix = false
  if not header_empty and head_rows[1] then
    local h2 = head_rows[1].cells[2]
    is_matrix = h2 ~= nil and cell_text(h2):match("^Impact") ~= nil
  end

  -- Column weights from content length.
  local widths = {}
  for j = 1, ncols do widths[j] = 3 end
  local function measure(rows)
    for _, r in ipairs(rows) do
      for j, c in ipairs(r.cells) do
        local t = cell_text(c)
        local w = #t
        if pill(t) then w = #t + 4 end
        widths[j] = math.max(widths[j], math.min(w, 46))
      end
    end
  end
  measure(body_rows)
  if not header_empty then measure(head_rows) end

  local cols = {}
  for j = 1, ncols do
    local align = tbl.colspecs[j][1]
    local a = "l"
    if align == "AlignRight" then a = "r" elseif align == "AlignCenter" or is_matrix then a = "c" end
    if is_matrix and j == 1 then a = "l" end
    cols[j] = string.format("X[%d,%s,m]", widths[j], a)
  end

  local opts = {
    "colspec={" .. table.concat(cols) .. "}",
    "width=\\linewidth",
    "rowsep=1.6pt",
    "cells={font=\\footnotesize}",
    "hlines={0.4pt,rulegray}",
  }
  local lines = {}
  local row_index = 0
  local function emit(rows)
    for _, r in ipairs(rows) do
      local cells = {}
      for _, c in ipairs(r.cells) do table.insert(cells, cell_latex(c)) end
      table.insert(lines, table.concat(cells, " & ") .. " \\\\")
      row_index = row_index + 1
    end
  end

  if header_empty then
    table.insert(opts, "column{1}={font=\\footnotesize\\bfseries, fg=muted}")
    table.insert(opts, "hline{1}={1.2pt,navy}")
  else
    table.insert(opts, "rowhead=" .. #head_rows)
    table.insert(opts, "row{1}={bg=navy, fg=white, font=\\footnotesize\\bfseries}")
    emit(head_rows)
    table.insert(opts, "row{even}={bg=zebra}")
  end
  emit(body_rows)

  local tex = "\\begin{longtblr}[theme=report]{" .. table.concat(opts, ", ") .. "}\n"
    .. table.concat(lines, "\n") .. "\n\\end{longtblr}"
  return pandoc.RawBlock("latex", tex)
end

-- Structure first (it reads the text of inline code), then inline code everywhere else.
return {
  { Link = Link, HorizontalRule = HorizontalRule, Header = Header, Para = Para, Table = Table },
  { Code = code_inline },
}
