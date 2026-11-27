-- Timeline generator: reads tool descriptions and a layout configuration and
-- emits TikZ code into the running LuaLaTeX document.

local timeline = {}

local TOOLS_PATH = "tools/tools.json"
local CONFIG_PATH = "diagram/config"
local SETTINGS_PATH = "config.json"

-- Default settings. Every value can be overridden in `config.json`; see
-- `apply_settings` for the keys.
local settings = {
    style = {
        ["font"] = "Roboto",
        ["font size"] = 12,
        ["name font size"] = 20,
        ["text color"] = "#363228",
        ["default type color"] = "#E0DAD5",
        ["paper border color"] = "#888888",
        ["affiliation color"] = "#816647",
        ["affiliation opacity"] = 0.07,
    },
    layout = {
        -- Horizontal gap between tools placed with `->`.
        ["step"] = 20,
        -- Tool box geometry (in points).
        ["box width"] = 120,
        ["padding"] = 10,
        ["name height"] = 20,
        ["text height"] = 14,
        ["chip height"] = 20,
        -- Vertical scale: each year from `start year` takes the height of the
        -- first entry whose `until` is not less than it, or `year height`.
        ["default year"] = 1994,
        ["start year"] = 1906,
        ["year heights"] = {
            { ["until"] = 1990, height = 2 },
            { ["until"] = 2000, height = 20 },
            { ["until"] = 2001, height = 40 },
            { ["until"] = 2004, height = 60 },
        },
        ["year height"] = 140,
    },
}

local STEP, BOX_WIDTH, PADDING, NAME_HEIGHT, TEXT_HEIGHT, CHIP_HEIGHT
local TEXT_COLOR, PAPER_BORDER_COLOR, DEFAULT_COLOR, AFFILIATION_COLOR
local AFFILIATION_OPACITY

-- Type name to fill color, from `types.<name>.color` in `config.json`.
local TYPE_COLORS = {}

-- Language name to chip color, from `languages` in `config.json` (colors
-- from GitHub Linguist, `lib/linguist/languages.yml`).
local LANGUAGE_COLORS = {}
local DEFAULT_LANGUAGE_COLOR = "888888"

-- `lualibs` (ConTeXt's Lua library, shipped with TeX Live) provides JSON
-- parsing and the string, table and file helpers used below.

require("lualibs")

local function json_decode(text, path)
    local result = utilities.json.tolua(text)
    if type(result) ~= "table" then
        error(path .. ": invalid JSON")
    end
    return result
end

-- Helpers.

local function read_file(path)
    return io.loaddata(path)
        or error(
            "Cannot open `"
                .. path
                .. "`; run LuaLaTeX from the repository root."
        )
end

-- Split into lines, keeping empty ones; no lines for an empty text.
local function split_lines(text)
    if text == nil or text == "" then
        return {}
    end
    return string.splitlines(text)
end

local TEX_ESCAPES = {
    ["\\"] = "\\textbackslash{}",
    ["{"] = "\\{",
    ["}"] = "\\}",
    ["$"] = "\\$",
    ["&"] = "\\&",
    ["#"] = "\\#",
    ["%"] = "\\%",
    ["_"] = "\\_",
    ["~"] = "\\textasciitilde{}",
    ["^"] = "\\textasciicircum{}",
}

local function escape(text)
    return (text:gsub("[\\{}$&#%%_~^]", TEX_ESCAPES))
end

local function year_height(year)
    for _, step in ipairs(settings.layout["year heights"]) do
        if year <= step["until"] then
            return step.height
        end
    end
    return settings.layout["year height"]
end

-- Convert a year into a vertical position.
local function year_y(year)
    local position = 0
    for current = settings.layout["start year"], year - 1 do
        position = position + year_height(current)
    end
    return position
end

local function type_color(type)
    return TYPE_COLORS[type] or DEFAULT_COLOR
end

-- Settings.

-- Convert `#RRGGBB` (or `none`) into the form used by `\definecolor`.
local function hex(value)
    if value == "none" then
        return value
    end
    return (value:gsub("^#", ""))
end

-- Read `config.json` (if present) on top of the defaults. Recognized keys:
--   `languages`: language name -> color, `default` for unknown languages;
--   `types`: type name -> { color = ... };
--   `style` and `layout`: see `settings` above.
local function apply_settings()
    local config = {}
    if lfs.isfile(SETTINGS_PATH) then
        config = json_decode(read_file(SETTINGS_PATH), SETTINGS_PATH)
    end

    for _, section in ipairs({ "style", "layout" }) do
        for key, value in pairs(config[section] or {}) do
            if settings[section][key] == nil then
                error(
                    string.format(
                        "%s: unknown key `%s.%s`",
                        SETTINGS_PATH,
                        section,
                        key
                    )
                )
            end
            settings[section][key] = value
        end
    end

    for name, type_settings in pairs(config.types or {}) do
        if type_settings.color then
            TYPE_COLORS[name] = hex(type_settings.color)
        end
    end
    for name, color in pairs(config.languages or {}) do
        if name == "default" then
            DEFAULT_LANGUAGE_COLOR = hex(color)
        else
            LANGUAGE_COLORS[name] = hex(color)
        end
    end

    local style, layout = settings.style, settings.layout
    STEP = layout["step"]
    BOX_WIDTH = layout["box width"]
    PADDING = layout["padding"]
    NAME_HEIGHT = layout["name height"]
    TEXT_HEIGHT = layout["text height"]
    CHIP_HEIGHT = layout["chip height"]
    TEXT_COLOR = hex(style["text color"])
    PAPER_BORDER_COLOR = hex(style["paper border color"])
    DEFAULT_COLOR = hex(style["default type color"])
    AFFILIATION_COLOR = hex(style["affiliation color"])
    AFFILIATION_OPACITY = style["affiliation opacity"]
end

-- Tool pictures.

local function new_picture(tool)
    local picture = {
        tool = tool,
        names = split_lines(tool.name),
        descriptions = split_lines(tool.description),
        authors = {},
        references = table.imerged(
            tool.uses or {},
            tool.based or {},
            tool.ir or {}
        ),
        languages = tool.languages or {},
        x = 0,
        y = year_y(tool.since),
    }
    for _, author in ipairs(tool.authors or {}) do
        if author ~= "..." then
            picture.authors[#picture.authors + 1] = author
        end
    end
    picture.width = BOX_WIDTH
    picture.height = PADDING * 2
        + (#picture.descriptions + 1) * TEXT_HEIGHT
        + #picture.names * NAME_HEIGHT
    return picture
end

-- Total height of everything drawn below the box: references and authors.
local function bottom_height(picture)
    return #picture.references * (CHIP_HEIGHT + 5)
        + (#picture.authors > 0 and 5 or 0)
        + #picture.authors * TEXT_HEIGHT
end

-- Height of the language chips drawn above the box.
local function top_height(picture)
    return #picture.languages > 0 and (CHIP_HEIGHT + 5) or 0
end

local function put_below(picture, other)
    picture.x = other.x
    local below_y = other.y
        + other.height
        + bottom_height(other)
        + 10
        + top_height(picture)
    picture.y = math.max(picture.y, below_y)
end

local function put_above(picture, other)
    picture.x = other.x
    local above_y = other.y
        - picture.height
        - bottom_height(picture)
        - 10
        - top_height(other)
    picture.y = math.min(picture.y, above_y)
end

-- Layout.

local function layout(tools, config_lines)
    local pictures = {}
    local order = {}
    for _, tool in ipairs(tools) do
        tool.since = tool.since or settings.layout["default year"]
        tool.id = tool.id or tool.name
        local picture = new_picture(tool)
        pictures[tool.id] = picture
        order[#order + 1] = picture
    end

    local affiliations = {}
    local line_number = 0

    local function get_picture(id)
        local picture = pictures[id]
        if not picture then
            error(
                string.format(
                    "%s:%d: unknown tool `%s`",
                    CONFIG_PATH,
                    line_number,
                    id
                )
            )
        end
        return picture
    end

    for _, line in ipairs(config_lines) do
        line_number = line_number + 1
        local parts = string.split(line, " ")
        local part_count = #parts

        if parts[1] == "->" then
            local picture = get_picture(parts[2])
            for index = 3, part_count do
                local next_picture = get_picture(parts[index])
                next_picture.x = picture.x + picture.width + STEP
                picture = next_picture
            end
        elseif parts[1] == "v" then
            for index = 3, part_count do
                put_below(
                    get_picture(parts[index]),
                    get_picture(parts[index - 1])
                )
            end
        elseif part_count == 2 then
            get_picture(parts[1]).x = tonumber(parts[2])
        elseif part_count == 3 then
            local first_picture = get_picture(parts[1])
            local second_picture = get_picture(parts[3])
            local operator = parts[2]
            if operator:sub(1, 2) == "->" then
                local extra_steps = tonumber(operator:sub(3)) or 0
                second_picture.x = first_picture.x
                    + first_picture.width
                    + STEP * (1 + extra_steps)
            elseif operator == "<-" then
                second_picture.x = first_picture.x - second_picture.width - STEP
            elseif operator == "v" then
                put_below(second_picture, first_picture)
            elseif operator == "^" then
                put_above(second_picture, first_picture)
            elseif operator == "|" then
                second_picture.y = first_picture.y
            end
        elseif part_count > 3 then
            -- `Name [ tool tool ... ]`: background area around tools.
            local area = { name = parts[1] }
            for index = 3, part_count do
                local picture = pictures[parts[index]]
                if picture then
                    local left = picture.x
                    local top = picture.y - top_height(picture)
                    local right = picture.x + picture.width
                    local bottom = picture.y
                        + picture.height
                        + bottom_height(picture)
                    area.left = math.min(area.left or left, left)
                    area.top = math.min(area.top or top, top)
                    area.right = math.max(area.right or right, right)
                    area.bottom = math.max(area.bottom or bottom, bottom)
                end
            end
            if area.left then
                affiliations[#affiliations + 1] = area
            end
        end
    end
    return order, pictures, affiliations
end

-- TikZ output.

local function render(order, pictures, affiliations)
    local lines = {}
    local defined_colors = {}

    local function emit(format, ...)
        lines[#lines + 1] = string.format(format, ...)
    end

    -- Return an xcolor name for a hex color, defining it on first use.
    local function color(hex_value)
        if hex_value == "none" then
            return "none"
        end
        hex_value = hex_value:upper()
        if not defined_colors[hex_value] then
            defined_colors[hex_value] = true
            table.insert(
                lines,
                1,
                string.format(
                    "\\definecolor{hex%s}{HTML}{%s}",
                    hex_value,
                    hex_value
                )
            )
        end
        return "hex" .. hex_value
    end

    local function text(x, y, content, options)
        emit(
            "\\node[anchor=base west,inner sep=0pt,text=%s%s] "
                .. "at (%.2f,%.2f) {%s};",
            color(TEXT_COLOR),
            options or "",
            x,
            y,
            content
        )
    end

    emit("\\begin{tikzpicture}[x=1pt,y=-1pt,font=\\timelinefont]")

    for _, area in ipairs(affiliations) do
        emit(
            "\\fill[%s,fill opacity=%g,rounded corners=20pt] "
                .. "(%.2f,%.2f) rectangle (%.2f,%.2f);",
            color(AFFILIATION_COLOR),
            AFFILIATION_OPACITY,
            area.left - 20,
            area.top - 20,
            area.right + 20,
            area.bottom + 20
        )
        emit(
            "\\node[anchor=base,inner sep=0pt,text=%s,font=\\timelinelarge] "
                .. "at (%.2f,%.2f) {%s};",
            color(TEXT_COLOR),
            (area.left + area.right) / 2,
            area.top - 30,
            escape((area.name:gsub("_", " ")))
        )
    end

    local chip_count = 0
    for _, picture in ipairs(order) do
        if picture.x ~= 0 then
            local tool = picture.tool
            local fill = color(type_color(tool.type))
            local stroke = tool.type == "paper" and color(PAPER_BORDER_COLOR)
                or "none"
            emit(
                "\\filldraw[fill=%s,draw=%s,rounded corners=5pt] "
                    .. "(%.2f,%.2f) rectangle ++(%.2f,%.2f);",
                fill,
                stroke,
                picture.x,
                picture.y,
                picture.width,
                picture.height
            )

            local offset = PADDING
            local spaced = tool.name:upper() == tool.name
            for _, name in ipairs(picture.names) do
                offset = offset + NAME_HEIGHT
                local content = escape(name)
                if spaced then
                    content = "\\textls[90]{" .. content .. "}"
                end
                text(
                    picture.x + PADDING,
                    picture.y + offset,
                    content,
                    ",font=\\timelinelarge"
                )
            end
            offset = offset + TEXT_HEIGHT
            text(
                picture.x + PADDING,
                picture.y + offset,
                tostring(math.tointeger(tool.since) or tool.since)
            )
            for _, description in ipairs(picture.descriptions) do
                offset = offset + TEXT_HEIGHT
                text(
                    picture.x + PADDING,
                    picture.y + offset,
                    escape(description)
                )
            end
            offset = offset + PADDING

            -- Language chips above the box, laid out left to right.
            local previous_chip
            for _, language in ipairs(picture.languages) do
                chip_count = chip_count + 1
                local chip_name = "chip" .. chip_count
                local position = previous_chip
                        and string.format(
                            "([xshift=5pt]%s.north east)",
                            previous_chip
                        )
                    or string.format(
                        "(%.2f,%.2f)",
                        picture.x,
                        picture.y - CHIP_HEIGHT - 5
                    )
                emit(
                    "\\node[chip,anchor=north west,fill=%s,text=white,"
                        .. "font=\\timelinefont\\bfseries] (%s) at %s {%s};",
                    color(LANGUAGE_COLORS[language] or DEFAULT_LANGUAGE_COLOR),
                    chip_name,
                    position,
                    escape(language)
                )
                previous_chip = chip_name
            end

            -- Chips for tools this tool uses or is based on.
            for _, reference in ipairs(picture.references) do
                offset = offset + 5
                local referenced = pictures[reference]
                local reference_color = referenced
                        and type_color(referenced.tool.type)
                    or DEFAULT_COLOR
                emit(
                    "\\node[chip,anchor=north west,fill=%s,text=%s] "
                        .. "at (%.2f,%.2f) {%s};",
                    color(reference_color),
                    color(TEXT_COLOR),
                    picture.x,
                    picture.y + offset,
                    escape(reference)
                )
                offset = offset + CHIP_HEIGHT
            end

            if #picture.authors > 0 then
                offset = offset + 5
                for _, author in ipairs(picture.authors) do
                    offset = offset + TEXT_HEIGHT
                    text(picture.x, picture.y + offset, escape(author))
                end
            end
        end
    end

    emit("\\end{tikzpicture}")
    return lines
end

-- Font setup; call from the preamble.
function timeline.preamble()
    apply_settings()
    local style = settings.style
    local function size(points)
        return string.format(
            "\\fontsize{%gpt}{%gpt}\\selectfont",
            points,
            points * 1.2
        )
    end
    tex.print({
        "\\setmainfont{" .. style["font"] .. "}",
        "\\newcommand\\timelinefont{" .. size(style["font size"]) .. "}",
        "\\newcommand\\timelinelarge{" .. size(style["name font size"]) .. "}",
    })
end

function timeline.draw()
    local data = json_decode(read_file(TOOLS_PATH), TOOLS_PATH)
    local config_lines = split_lines(read_file(CONFIG_PATH))
    local order, pictures, affiliations = layout(data.tools, config_lines)
    tex.print(render(order, pictures, affiliations))
end

return timeline
