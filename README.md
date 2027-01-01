## 介绍

我自己的 Zig 工具库，收集平时反复用到的功能，需要时直接拿来用。

## 引入

添加依赖：

```bash
zig fetch --save git+https://github.com/dakai-chen/mylibz
```

然后配置 `build.zig`：

```zig
const mylibz_dep = b.dependency("mylibz", .{
    .target = target,
    .optimize = optimize,
});
const mylibz_mod = mylibz_dep.module("mylibz");
exe.root_module.addImport("mylibz", mylibz_mod);
```

## 说明

个人自用，接口会随手改，不保证兼容。
