# Neovim Java and Spring Cloud debugging

This configuration supports Java launch debugging for Maven multi-module Spring Cloud projects through the Overseer Services panel.

## Chinese Java properties and project search

Java `.properties` files containing printable Unicode escapes open as readable text. For example,
`name=\u4e2d\u6587` appears as `name=中文`, and `/中文` uses Neovim's normal search.
Saving retains the escaped file format, original spellings on unchanged lines, and existing line endings.
Decoded buffers use the detected encoding and line endings even in a project with EditorConfig defaults.
Files that already contain UTF-8 Chinese retain their format.

Cmd+Shift+F (or `<leader>fs`) searches decoded `.properties` contents through a ripgrep preprocessor.
The result list, preview, match highlights, and file jumps use the same decoded text and byte positions.
Literal/regex, case, whole-word, and file-mask controls continue to work. Other file types use normal ripgrep
search. Literal searches keep leading and trailing spaces, so `mail_job ` only matches occurrences followed by a
space. The toolbar controls can also be clicked with the mouse, and their labels compact automatically in narrow
windows. The preprocessor uses the installed Neovim 0.12 executable and adds one small process per properties file.

In Neo-tree, Cmd+Shift+F or `<leader>fs` searches the file under the cursor or recursively searches the
directory under the cursor, including collapsed subdirectories. The Results header shows the search path.
Directory searches use the usual file masks and ignore rules. Choosing a single file takes precedence over
the mask. Press Esc to return to Neo-tree or Enter to open a match in the editor. Starting a search in the
editor still searches the project.

Project search reads saved disk contents, so save edits before searching across files. Standalone `rg`
commands and other applications still see the original escaped text. To inspect a properties file's raw bytes
in Neovim, use `:edit! ++enc=utf-8` after saving any changes; reopen it normally to restore decoded editing.

IGit uses the same escaping as the properties writer for hunk signs, change counts and blame.
Unsaved Chinese edits appear on the affected lines. To stage or restore a decoded file, use Git
on its saved contents.

### Search from Yazi

In Yazi, Cmd+Shift+F searches the focused file or recursively searches the focused directory using the same
Find in Files window, filters, decoded `.properties` search, and preview as Neo-tree. The scope is requested
from Yazi when the shortcut is pressed, so it follows the live focused item rather than Yazi's current
directory or multi-selection. An empty directory or invalid path cancels the search instead of falling back
to a cached path. The built-in yazi.nvim `Ctrl+S` search is unchanged.

Press Esc to return to Yazi with its existing directory and focus. Press Enter to open the selected match and
hide Yazi in the background so its browsing state and unfinished tasks remain intact. Cmd+E restores that
hidden Yazi window with its directory, focus, and selection. When Yazi is already visible, Cmd+E keeps its
existing close behavior. If Yazi does not report a usable focused path in time, Neovim shows a warning and
returns to the terminal. Starting a search from a code buffer still covers the whole project.

### History from Yazi

In Yazi, Cmd+Shift+H opens the IGit log for the live focused file or directory, matching the Neo-tree
history flow. A focused file uses IGit file history; a focused directory uses IGit directory history
(`--directory-history`), including its subdirectories. The live focused item is requested from Yazi when
the shortcut is pressed, so multi-selection or Yazi's current directory does not widen the scope. An empty
directory, invalid path, or directory symlink shows a warning and keeps you in Yazi without opening IGit.

File history needs `igit.nvim` and an IGit executable that supports log for a path. Directory history
additionally needs the IGit `directory-history` capability. Closing IGit returns focus to the same Yazi
window and restores terminal input mode automatically.

### Search regression tests

Run these from this `nvim` directory:

```sh
nvim --headless -u NONE -i NONE -n -l tests/yazi_search_spec.lua
nvim --headless -u NONE -i NONE -n -l tests/yazi_search_integration_spec.lua
```

The first test uses stubs to check DDS validation, request correlation, timeouts, Enter hiding, Cmd+E
restoration, and Cmd+Shift+H dispatch to file or directory history, including symlink rejection and IGit
errors. The integration test requires the installed `yazi`, `ya`, `rg`, `yazi.nvim`, and `snacks.nvim`.
It drives a real Yazi process against a temporary project and checks directory and single-file search scopes,
Unicode and quoted paths, decoded properties, empty directories, multi-selection, Esc, Enter, and restoration.
When `igit.nvim` and an IGit executable with the `directory-history` capability are available, it also opens
real file and directory histories, verifies their arguments and project cwd, and confirms closing IGit returns
to Yazi with terminal input restored; otherwise the history checks print a skip reason.

## Panel switching

Cmd+Shift+O (Files), Cmd+Shift+F (Find in Files), Cmd+E (Yazi), Cmd+D (LazyDB), and Cmd+G (IGit) work from
each panel as well as from editor buffers. Search picker shortcuts work from the input, result list, and preview
windows, including while the input is in Insert mode.

In Snacks pickers, `▎` follows the cursor and `●` marks items selected with Tab. In dark TokyoNight,
matches stay gold as the cursor moves. Files shows the filename first and shortens long directories
around the matched segments, module and nearest parent. Searching and opening still use the full path.
Find in Files puts the matching code first, followed by a compact path and a right-aligned line number.
LSP References puts the filename first, with a module hint for duplicate names when space permits.
The next column shows the call site. Both lists shorten long lines around the match and keep the
original byte positions for preview and navigation.

Switching between Files and Find in Files carries the exact live input text, including leading and trailing
spaces, Unicode text, and queries with no results, together with the picker's working directory. When a search
starts from Yazi, Files and Find in Files keep the Yazi scope; Yazi's own Cmd+Shift+F still searches the focused
file or directory. A search opened above Yazi returns to the same Yazi window on Esc or Cmd+E. Switching from a
Yazi-scoped search to LazyDB or IGit hides Yazi, and Cmd+E restores the same session and terminal input mode.

Repeating a search shortcut focuses its input window. In Yazi, Cmd+E keeps its close behavior. In LazyDB and IGit,
the active panel's shortcut hides the pane and preserves its session.

Standalone Kitty overlays keep their existing Cmd+Shift+F LazyDB maximize behavior. Embedded LazyDB inside Neovim
also carries the host window's `IS_NVIM` marker, so `kitty/kitty.conf` routes Cmd+Shift+F back to Neovim to switch
panels; reload Kitty configuration after updating it.

```sh
nvim --headless -u NONE -i NONE -n -l tests/panel_switch_spec.lua
nvim --headless -u NONE -i NONE -n -l tests/file_picker_spec.lua
nvim --headless -u NONE -i NONE -n -l tests/picker_style_spec.lua
```

`panel_switch_spec.lua` covers picker key configuration, exact query/cwd/context handoff, same-panel focus,
Yazi cancellation and session hiding, and buffer-local terminal mappings. `file_picker_spec.lua` also verifies
Yazi single-file, directory, out-of-project, and vanished scopes.

## Prerequisites

- JDK 25 or newer to run jdtls and the Spring language server. Discovery uses an installed SDKMAN JDK automatically, including `25.0.2-amzn` on this machine. Set `NVIM_JAVA_HOME` or `JAVA_HOME_25` to select another compatible language-server JDK. An incompatible `NVIM_JAVA_HOME` produces an explicit error and prevents either server from launching on the project's JVM.
- Keep `JAVA_HOME` on the project's existing JDK. It remains the default project runtime in `java.configuration.runtimes`; Maven and Spring Boot service processes inherit the original environment. Maven/Gradle compiler settings and version-specific project runtimes remain independent of the language-server JVM.
- Maven available as `mvn`.
- A repository containing one or more classes annotated with `@SpringBootApplication`.
- Mason packages `jdtls`, `vscode-spring-boot-tools`, `java-debug-adapter`, and `java-test`.

`mason-tool-installer.nvim` installs the debug and test packages automatically. To install them immediately, run:

```vim
:MasonToolsInstall
```

After the first installation, restart Neovim before opening the project so jdtls receives the new bundles during initialization.

## Run and debug a service

1. Open the repository in Neovim and use `<leader>oo` to open Services.
2. Select a Maven build profile with `p` if needed. Each service can override the Maven profile, Spring profile, JVM options, application arguments and environment in `.nvim/services.json`.
3. Select a service. Press `s` to run it or set a breakpoint with `<leader>db` and press `<leader>d` in the panel to debug it.
4. Save changes to shared modules and press `r` for a fresh Run. Press `S` to stop the service.

For Maven services, both modes wait for JDT LS to import the workspace. They compile the selected services and their upstream modules with `mvn -pl <modules> -am compile` and launch the main class with the project JVM and classpath resolved by JDT LS. Sibling modules load from their workspace build outputs. Maven processes resources with the selected profile.

Compatible Run and Debug requests within 350 ms of the first request are compiled together when they share the
same reactor, Maven profile, and build environment. After compilation succeeds, all services in the batch launch
in parallel. A later batch waits until services launched by the previous batch report Spring Boot readiness, stop,
fail, or reach the 120-second startup limit before recompiling shared Maven outputs. Different profiles or build
environments use separate FIFO batches. Stopping one waiting service cancels only that launch; the shared compiler
stops when every service waiting on it is cancelled.

On each new JDT LS connection, Services resolves one launch configuration first to let Eclipse initialize its Maven
classpath provider. Other services then resolve their own configurations in parallel. If JDT LS reports that the
m2e classpath provider is missing, Services retries only the classpath request after 100, 300, and 600 ms.

The service whose log is displayed has a persistent highlighted row and a `▸` marker, including when
keyboard focus moves into the log. The log header repeats its name and status/ready port, with
`[FOLLOW]`, `[PAUSED - … new - G tail]`, or `[TERMINAL]` at the right. Narrow panes prioritize the service
name over secondary details. Reopening the panel restores the previous service; the first opening
displays the first available service.

The debug action stops an existing Run before launching DAP. Press `r` on a debugging service to start it in Run mode.

## Project-specific options

Create `.nvim/java-debug.json` in the repository root when a service needs custom JVM arguments, application arguments, environment variables, or a working directory:

```json
{
  "defaults": {
    "vmArgs": "-Xms512m -Xmx2g",
    "env": {
      "NACOS_ADDR": "127.0.0.1:8848"
    }
  },
  "services": {
    "com.example.order.OrderApplication": {
      "args": "--server.port=8082",
      "env": {
        "LOG_LEVEL": "debug"
      }
    }
  }
}
```

`defaults` applies to every service. `services` is keyed by the fully qualified Spring Boot main class and overrides defaults. The profile selected in the panel is appended as `-Dspring.profiles.active=<profile>`.

## Maven dashboard

Open a `pom.xml` or a source file in the Maven project, then use:

- `<leader>om` or `:Maven` to toggle the right-side Maven project panel.
- `<leader>op` or `:MavenProfiles` to select Maven build profiles.
- `<leader>ox` or `:MavenExec` to open the upstream Maven command picker.
- `<leader>of` or `:MavenFavorites` to open favorite Maven commands.
- `:MavenProfilesClear` to remove the selected Maven build profiles.

The Maven mappings resolve the project root from the active buffer before opening the upstream UI. `<leader>op` runs
`mvn help:all-profiles` for the current Maven project and stores selections in
`stdpath("state")/maven/profiles.json`. The Services panel uses the primary Maven profile for its build. A service can select a separate Spring runtime profile in `.nvim/services.json`. It adds `-P=<profiles>` to Lifecycle, plugin-goal, and custom-command
actions launched from the Maven project tree. The upstream `:MavenExec` and dependency metadata loaders do not use
these default arguments, so include `-P=<profiles>` manually in those commands when needed.

## Java startup and persistent state

Each repository reuses two directories under `stdpath("cache")/jdtls/`:

- `workspace/<project>-<root-hash>-<toolchain-hash>` stores Eclipse projects, imported build models, and Java indexes.
- `config/<project>-<root-hash>-<toolchain-hash>` stores the OSGi extension registry and framework configuration.

The existing workspace names are preserved. The separate `-configuration` directory prevents projects from inheriting
stale extension registrations from Mason's shared installation directory. Updating jdtls, Spring extensions, or Java
Debug changes the toolchain fingerprint and selects new directories. Ordinary restarts reuse both directories.
The first startup after this configuration change initializes the new OSGi directory.

JDK discovery reads each installation's `release` file instead of starting a JVM for every version check. Java and
Spring share a process-local cache that is invalidated when candidate paths, overrides, symlink targets, or JDK metadata
change. Metadata-less installations use `java -version` with a three-second timeout. Launcher preference is
`NVIM_JAVA_HOME`, then `JAVA_HOME_25`, then SDKMAN, then other Java environment variables; only Java 25+ is eligible.
Within one source, discovery prefers the lowest supported major version and its newest patch.

The validated `JAVA_HOME` is the default project runtime, including its exact installation when the language server
uses another patch of the same major version. When no valid `JAVA_HOME` is available, the launcher is the fallback
default for projects without build-tool settings. Discovery never changes the editor's global `JAVA_HOME` or `PATH`.
Java 8/11/17/21 installations remain available for version-specific project settings.

Project settings are sent during JDTLS initialization so the server configures project VMs before importing projects
and loading Java Debug/Spring extensions. The explicit runtime list disables jdtls's duplicate VM installation scan.
The Maven project cache is increased to 128, and both language servers receive a ten-second graceful shutdown window so
they can save state before being terminated. On `VimLeavePre`, the Java LSP process groups are handed to a detached
cleanup helper before Neovim exits, so quitting no longer blocks on language-server shutdown. The helper waits up to
ten seconds for a clean shutdown, then sends `TERM` and waits up to 750 ms before sending `KILL` if needed, so no Java
LSP process remains. Spring Boot classpath listener commands are forwarded asynchronously, avoiding
the plugin's eight-second main-thread wait while preserving Spring completion and classpath updates. Other language
servers keep their existing exit behavior. Automatic builds, dependency source downloads, Lombok, Spring support, and
application debugging remain enabled.

The ten-second window does not repair an indexer deadlock. During testing with the installed jdtls 1.60.0, shutting down
immediately after first-import diagnostics could leave Eclipse waiting for its indexing thread, eventually causing
forced termination. The benchmark also waits for a successful indexed workspace-symbol search before testing
shutdown; a working definition response alone does not mean initial indexing has finished.

Fully exit and reopen Neovim to load these Lua changes. `:JdtRestart` alone in an already-running session reuses its
loaded configuration. Existing caches are retained; if a workspace already reports corruption, use `<leader>lc` to
select and confirm rebuilding that workspace. Rebuilding indexes makes the following startup slower.

To measure the real installed Java and Spring servers against a disposable Maven project:

```sh
cd ~/.config/nvim
bench_dir="$(mktemp -d "${TMPDIR:-/tmp}/nvim-java-startup.XXXXXX")"
for run in 1 2 3; do
  XDG_CACHE_HOME="$bench_dir/cache" XDG_STATE_HOME="$bench_dir/state" \
    nvim --headless -u NONE -i NONE -l tests/jdtls_startup_bench.lua "$bench_dir"
done
```

Install JDK 17 and JDK 25+ before running this Java 17 fixture. The first run creates the benchmark's project, workspace,
and OSGi configuration; subsequent runs reuse them.
`JDTLS_BENCH` reports milliseconds from setup to client attachment, `ServiceReady`, a successful cross-file definition
response, and an indexed workspace-symbol search, plus shutdown duration and exit codes. It also checks that Spring
and Java Debug extensions are available, semantic tokens distinguish variables/parameters/fields/classes/methods,
and the imported project retains Java 17 source/target/compliance and its JDK while the server runs on Java 25+.
Dependencies already present in the local Maven repository are shared.
This small fixture does not predict startup time for a large Spring multi-module repository, and `ServiceReady`
alone does not prove navigation is responsive.

On November 16, 2026, two fresh fixtures and three subsequent restarts passed these checks. Cold definition responses
ranged from 3.42 to 11.97 seconds; restarts ranged from 2.73 to 3.80 seconds, with clean Java/Spring exits in
0.48–1.06 seconds after indexed symbol search. These measurements include language-server setup, not a full editor
startup, and vary with system load. In a separate comparison against the previous runtime-discovery implementation,
two successive discovery calls took 846/490 ms before this change and 47/0.61 ms afterward.

After the Java 25 launcher update on the same date, JDTLS 1.63.0 completed cold/warm definition checks in 4.71/2.49
seconds, with clean Java/Spring shutdowns in 0.39/0.90 seconds. Both runs returned 17 semantic tokens, retained the
Java 17 project JDK and compiler settings, and exposed Spring and Java Debug commands. The warm run also used
Java 17 as the parent process's `JAVA_HOME`.

## MyBatis navigation

In Maven projects, place the cursor on a Java method name or inside a quoted Mapper XML attribute value.

| Cursor | `gd` | `gD` | `gu` |
| --- | --- | --- | --- |
| Java Mapper method or call | Java definition or declaration | XML statement | Java references |
| XML statement `id` | Mapper interface method | Default LSP action | Java references |
| XML `resultType`, `parameterType`, or another Java type attribute | Java type in the project | Default LSP action | Default LSP action |
| XML `<include refid="…">` | Matching `<sql id="…">` in the current or explicitly named namespace | Default LSP action | Default LSP action |
| XML `<sql id="…">` | Default LSP action | Default LSP action | Matching `<include refid="…">` references |

The XML shortcuts use the Java and XML Tree-sitter parsers. Only `select`, `insert`, `update`, and `delete`
statement IDs link to Mapper methods. SQL text, quotes, and comments keep the usual editor shortcuts.
On a statement ID, `gu` loads the interface in the background and waits for JDTLS. On a SQL fragment ID,
`gu` searches Mapper XML files in the Maven project for direct includes without starting Java. Short `refid`
values match within the same namespace. Fully qualified references can also come from other Mappers.
One reference opens directly. Multiple references use the same Snacks picker as Java, and canceling
keeps the XML cursor in place.

## MyBatis diagnostics

Mapper XML buffers show SQL fragment problems under the `mybatis` diagnostic source:

| Code | Severity | Message | Meaning |
| --- | --- | --- | --- |
| `unused-mybatis-sql-fragment` | Warning | `not used: <sql id="…">` | No `<include>` references this fragment in its namespace |
| `unresolved-mybatis-include` | Error | `SQL fragment not found: <include refid="…">` | No matching `<sql>` definition exists in scope |

Diagnostics underline only the `id` or `refid` value inside the quotes. The XML namespace uses its own
virtual-text configuration so warnings appear inline even though global virtual text is limited to errors.
The existing Java Mapper missing-statement diagnostics are unchanged.

Fragments are indexed across the Maven reactor, excluding `target/`. A short `refid` resolves only in the
current file's Mapper namespace; a qualified `refid` resolves in the explicitly named namespace, including
from other Mapper files. Loaded buffers contribute unsaved content. XML comments and SQL text are ignored.
References containing `${…}` are dynamic, so they are not reported as unresolved and suppress unused
warnings conservatively. The index refreshes on opening a Mapper, entering or editing its buffer, leaving
Insert mode, and saving; loaded dependent Mapper buffers update together. Discarding changes by unloading
a modified Mapper switches those diagnostics back to its on-disk contents. Parsed XML is cached per
buffer change tick or disk file metadata.

## Java highlighting

The JB theme distinguishes Java symbol roles in both dark and light backgrounds:

| Role | Color |
| --- | --- |
| Local variables | Existing theme gray |
| Parameters | Muted warm yellow |
| Instance/static fields and constants | Existing theme purple |
| Classes, interfaces, enums, type parameters | Teal |
| Method declarations | Blue |
| Method calls | Lighter blue |

Java-specific Tree-sitter and semantic groups share these roles. Static/final modifier styling is retained, and
switching back to JB reapplies the overrides. Global groups and other languages keep their theme colors.

JDTLS reference counts render at the end of the declaration line instead of above it. The counts refresh after
leaving Insert mode, saving, switching buffers, and when the language server requests a CodeLens refresh. The
built-in Neovim virtual-line renderer remains in use for other file types.

Tree-sitter supplies the initial syntax colors. JDTLS semantic tokens distinguish bare field references from local
variables and apply parameter colors to usages after the language server attaches. A gray field usage together
with a purple declaration can therefore indicate a missing JDTLS client rather than a terminal color issue.
Use `:LspInfo` to check attachment and `:Inspect` on the symbol to inspect its captures and semantic groups.

Tree-sitter checks already-loaded buffers, filetype detection, and buffer entry. Startup parser installation runs
asynchronously and retries failed buffers when its task finishes. Missing parsers or invalid highlight/injection
queries remain retryable; persistent failures report the language, original error, and `:TSUpdate <language>` /
`:TSLog` commands once per distinct error. Re-entering a buffer retries activation without restarting a working
highlighter. Terminal, prompt, and other special buffers are skipped. SCSS and mapped filetypes use the installed
language list, and repeated setup replaces its autocmds.

## Useful commands

- `:Mason` checks whether Java tools are installed.
- `:LspInfo` checks whether jdtls is attached to the main-class source file.
- `:JdtRestart` restarts jdtls after installing or changing bundles.
- `<leader>jd` refreshes jdtls-discovered Java launch configurations.
- `<leader>dr` opens the DAP REPL.
- `<leader>os` stops all normal and debugging services.

If the panel reports that Java Debug was not loaded, run `:MasonToolsInstall`, restart Neovim, reopen a Java file, and verify that jdtls exposes `JdtUpdateDebugConfig`.

`:JdtUpdateConfig` refreshes the imported Maven model after changing a `pom.xml` or profile. Use it for build-model
changes instead of routinely deleting the persistent workspace.

Java Test debugging through `<leader>jt` and `<leader>jT` is temporarily disabled because the current Mason `java-test` bundle requires ASM `[9.9,9.10)`, while the installed jdtls provides ASM `9.10.1`. Spring application debugging is unaffected.
