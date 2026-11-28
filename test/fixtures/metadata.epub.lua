-- comment before the table
--[[ long comment
with a bracket ] inside
]]
return {
    ["annotations"] = {
        {
            ["chapter"] = "Chapter I",
            ["color"] = "yellow",
            ["datetime"] = "2024-06-01 12:34:56",
            ["drawer"] = "lighten",
            ["page"] = 10,
            ["text"] = "The highlighted sentence.",
            ["note"] = "a koreader note",
        },
        {
            ["chapter"] = "Chapter I",
            ["color"] = "red",
            ["datetime"] = "2024-06-02 08:00:00",
            ["text"] = "He said \"hello\" and left.",
            ["note"] = "",
        },
        {
            ["text"] = "   ",
            ["note"] = "empty text is skipped",
        },
    },
    ["doc_props"] = {
        ["authors"] = "Ada Lovelace",
        ["title"] = "Notes on the Engine",
    },
    ["highlight"] = {
        [7] = {
            ["text"] = "From the older highlight table.",
            ["color"] = "green",
        },
    },
}
