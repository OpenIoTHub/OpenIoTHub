- [构建 Flatpak](#构建-flatpak)
  - [构建](#构建)
    - [为应用创建 Flatpak 仓库](#为应用创建-flatpak-仓库)
      - [发布到应用商店](#发布到应用商店)
    - [把 Flatpak 仓库打成可安装的 `.flatpak` 文件](#把-flatpak-仓库打成可安装的-flatpak-文件)
    - [现在有了一个可以在任何装有 Flatpak 的机器上安装的 `.flatpak` 文件](#现在有了一个可以在任何装有-flatpak-的机器上安装的-flatpak-文件)
    - [可以确认它已经安装](#可以确认它已经安装)

# 构建 Flatpak

[English](README.md)

我们把这里设想成一个单独的 git 仓库，只放构建 Flatpak 所需的信息，因为应用提交到 Flathub 时就是这样构建的。

重要的配置文件如下：

- `com.example.FlutterApp.yml` — Flatpak 清单，包含 Flatpak 配置以及到哪里获取构建文件
- `build-flatpak.sh` — 清单会调用的 shell 脚本，用来组装 Flatpak

## 构建

**应在较旧的 Linux 版本上构建，以便能在尽可能多的 Linux 环境中运行。建议使用 Docker，或在 GitHub Actions 之类的 CI 上选用仍受支持的最旧 Ubuntu LTS。**

### 为应用创建 Flatpak 仓库

这基本上就是 Flathub 构建时会发生的事。

```bash
flatpak-builder --force-clean build-dir com.example.FlutterApp.yml --repo=repo
```

#### 发布到应用商店

这一步成功之后，就可以[提交到 Flathub 这类应用商店](https://github.com/flathub/flathub/wiki/App-Submission)。

<br>

---

<br>

*如果只是想在本地试装，下面的步骤是可选的。要发布到 Flathub，只需要上面第一步成功。*

### 把 Flatpak 仓库打成可安装的 `.flatpak` 文件

为 Flathub 构建时不会做这一步。

```bash
flatpak build-bundle repo com.example.FlutterApp.flatpak com.example.FlutterApp
```

### 现在有了一个可以在任何装有 Flatpak 的机器上安装的 `.flatpak` 文件：

```bash
flatpak install --user com.example.FlutterApp.flatpak
```

### 可以确认它已经安装：

```bash
flatpak list --app | grep com.example.FlutterApp
```

> Flutter App	com.example.FlutterApp	1.0.0	master	flutterapp-origin	user

在系统应用菜单里搜索 “Flutter App”，应该能看到名称和图标都正确的条目。

也可以卸掉这个用来测试的 Flatpak：

```bash
flatpak remove com.example.FlutterApp
```
