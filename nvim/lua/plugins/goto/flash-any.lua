return {
  "dirichy/flash-any.nvim",
  branch = "main",
  dependencies = { "folke/flash.nvim", "dirichy/flash-any-pinyin.nvim" },
  build = "lua/flash-any/compiler.lua",
  keys = {
    {
      "<leader>fp",
      function() require("flash-any").jump() end,
      mode = { "n", "x", "o" },
      desc = "Flash jump (Xiaohe Shuangpin)",
    },
  },
  opts = {
    sources = { { name = "pinyin", scheme = "flypy" } },
  },
}
