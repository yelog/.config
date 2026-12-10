# Java 补全图标实施方案

把 Java 补全菜单中的类、接口、枚举和注解分别显示为 IDEA 的蓝色圈 C、绿色圈 I、紫色圈 E 和绿色 @，并覆盖 record、成员及包名。参照本机 IntelliJ IDEA 2026.2.2 的 `expui/nodes` 图标，使用现有 JetBrainsMono Nerd Font 在终端绘制。

## 实现

1. 在 `lua/plugins/lsp/cmp.lua` 的 blink.cmp LSP provider 上装饰候选项。只处理 Java 缓冲区中 JDT LS 提供的条目，只写入图标及其高亮。候选的类型、编辑范围和自动导入仍由服务器提供。
2. 在 `lua/custom/java_completion.lua` 复用 `jb.icons` 的圈字图标，补上注解和 record 等 Java 特有的映射。从 IDEA 图标取深浅两套前景色，随 Neovim 配色切换。
3. JDT LS 1.63 把注解声明和普通接口都报告为 `Interface`。在输入注解名的位置显示 @，在普通类型位置采用服务器提供的种类。渲染过程中无需为候选逐项请求文档或扫描项目。

## 验收

- 用 `nvim --headless -u NONE -i NONE -l tests/java_completion_spec.lua` 覆盖裸 @、限定名、注解参数、普通接口、record、成员，以及混合来源和主题切换。
- 在临时 Maven 工程中，通过真实 JDT LS 和 blink.cmp 打开补全菜单，检查显示出来的字形和高亮，再接受未导入的 JDK 类型并检查插入文本和 import。

## 实测结果

- Neovim 0.12.4 的真实弹窗中，两个同名的 `FileFilter` 分别显示为绿色圈 I（`java.io`）和蓝色圈 C（`javax.swing.filechooser`）。`@Override`、`@Deprecated` 和限定名 `@java.lang.Dep…` 都显示绿色 @。已核对终端网格中实际生效的字形与前景色。
- 类、接口、枚举、record、方法、构造器、字段、常量和枚举成员均用真实候选验证。补全图标、Java 语法高亮、JDT LS 启动及配置回归测试通过。
- 按回车选择 `java.io.File` 成功插入类型并添加 import。原配置和新配置均使用 blink.cmp 默认的 100 毫秒解析等待上限。类型首次解析超过该上限时，立即确认候选可能只插入类型名。
