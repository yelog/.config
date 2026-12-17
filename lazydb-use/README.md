# LazyDB 版本切换

`lazydb-use` 决定 Kitty 和 Neovim 的 Cmd+D 以及 Neovim SQL/XML 语言服务下次启动时使用哪个程序。直接输入 `lazydb` 和 Codex MCP 仍使用安装版。

```sh
lazydb-use stable    # 安装版，跟随安装器升级
lazydb-use debug     # 本地 Cargo 调试版
lazydb-use release   # 本地 Cargo 优化版
lazydb-use status    # 查看模式、入口、真实路径、文件修改时间和版本
lazydb-use path      # 只输出真实路径
```

版本号可能相同，请通过 `status` 的 `Executable` 确认来源。要从终端临时运行所选版本，可用 `"$(lazydb-use path)"`。

## 已有会话

- Kitty 退出当前 LazyDB 覆盖窗后，再按 Cmd+D 即可使用所选版本。
- Neovim 的 Cmd+D 会复用当前标签页的会话。保存编辑并处理好未完成的事务后，执行 `:LazyDBRestart` 重启该标签页的 TUI。需要同时更新语言服务时，执行 `:LazyDBLspRestart`。
- 重新编译同一路径后，也需要重新启动对应进程。各版本默认共用 `~/lazydb` 的连接和工作区。测试存储迁移时可单独设置 `LAZYDB_CONFIG_HOME` 并使用测试连接。

## 首次安装与编译

新机器上先安装 LazyDB，确认 `~/.local/bin/lazydb` 可用，再创建命令并初始化选择。

```sh
mkdir -p "$HOME/.local/bin"
ln -s "$HOME/.config/lazydb-use/launcher.py" "$HOME/.local/bin/lazydb-use"
"$HOME/.local/bin/lazydb-use" stable
```

选择器不会触发构建。本机的 `.cargo/config.toml` 将输出目录设为 `~/Library/Caches/lazydb-target`。需要更新本地产物时，从目标工作树的根目录运行对应命令。

```sh
cd ~/workspace/tui/lazydb
cargo build --locked --bin lazydb            # debug/lazydb
cargo build --locked --release --bin lazydb  # release/lazydb
```

选择器和两个客户端共用 `${XDG_STATE_HOME:-$HOME/.local/state}/lazydb/launcher/lazydb`。自定义时请在三个环境里使用相同的绝对状态目录。切换前会检查目标可执行性，失败时保留原选择。已选文件被清理后，重新编译或执行 `lazydb-use stable` 即可恢复。

## 本地测试

```sh
cd ~/.config
python3 -B -m unittest discover -s lazydb-use/tests
python3 -B -m unittest discover -s kitty/tests -p 'test_toggle_lazydb.py'
nvim --headless -u NONE -i NONE -n -l nvim/tests/lazydb_launcher_spec.lua
```
