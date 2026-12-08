# SFTP 文件传输

## 需要什么

| 东西 | 包 | 为什么 |
|---|---|---|
| SSH 服务 | `dropbear` | OpenWrt 默认就有 |
| SFTP helper | `openssh-sftp-server` | ★ 关键 ★ |

> ★ 为什么必须有 `openssh-sftp-server` ★
>
> `dropbear` 编译时就带上了 SFTP 支持（`CONFIG_DROPBEAR_SFTPSERVER`），
> 但 **dropbear 包里不含 `sftp-server` 这个 helper** ——
> 它在 `openssh-sftp-server` 包里。
>
> 没有 helper 的话 SFTP 子系统起不来，客户端会报"连接被关闭"。
> VS Code 的 SFTP 扩展就是这么表现的 —— 它在等 SFTP 子系统的 banner，
> 等不到就断开。

我们的固件两个都带了（`configs/pt1570-h10-cu-2p5g.config` 里）：

```conf
CONFIG_PACKAGE_openssh-sftp-server=y
```

## 验证

```sh
ls -la /usr/lib/sftp-server /usr/libexec/sftp-server
```

## 用法

### VS Code

`.vscode/sftp.json`：

```json
{
  "name": "PT1570-H10-CU",
  "host": "10.0.0.1",
  "protocol": "sftp",
  "port": 22,
  "username": "root",
  "password": "",
  "remotePath": "/root",
  "uploadOnSave": true
}
```

### 命令行

```sh
sftp root@10.0.0.1
```

或者直接传：

```sh
scp file root@10.0.0.1:/tmp/
```

## 常见问题

| 现象 | 原因 | 怎么办 |
|---|---|---|
| "连接被关闭" | 缺 `sftp-server` helper | `apk add openssh-sftp-server` |
| 连不上 | dropbear 没起来 / IP 不对 | `ps w \| grep dropbear`、确认地址是 `10.0.0.1` |
| 传大文件断 | 无线信号 | 有线接 |
| 权限拒绝 | 路径不存在或没权限 | `mkdir -p` 后重试 |
