# Claude Code 用量与订阅额度

在「设置 → 数据源 → Claude Code」中分别配置桌面会话检测和本机额度缓存。两个选项默认关闭。独立 CLI 的默认日志扫描仍然可用。

## 本地用量

Pulse 扫描 `~/.claude/projects`、XDG 配置目录和 `CLAUDE_CONFIG_DIR` 下的 projects 目录。若使用其他目录，可手动添加 Claude 配置目录或日志目录。移除目录会停止后续扫描，已入库的统计仍然保留。

开启桌面检测后，Pulse 检查 Claude.app，并从 `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_*.json` 提取 cliSessionId，匹配 JSONL 文件名。已在 Claude Desktop 内置 Claude Code 2.1.353 上观察到对应的 projects 日志。其他版本和远程会话可能采用不同位置。仅有会话元数据时不会推算用量。

JSONL 中的 assistant 消息提供模型、会话和 Token 计数。相同消息 ID 和请求 ID 生成相同事件主键，重复扫描和跨目录副本不会重复累加。输入包含缓存读取和写入，API 等价费用沿用现有定价规则。

## 额度来源

每次刷新都会读取全部可用来源，按窗口选用时间最新的有效记录。记录的新旧只影响标注：超过 30 分钟标为「非实时」并写明记录时间。

1. 在线查询（最及时，默认关闭）。沿用现有 Claude Code CLI 授权开关，只读查询官方额度接口，两次至少间隔 1 分钟，不受本地记录影响。遇到限流按返回时间退避，网络或服务器出错时按 1、2、5、15 分钟退避。登录凭据过期或被拒绝后不再重复请求，直到 Claude Code 自己换发新的凭据。Pulse 不刷新凭据，也不提取 Claude Desktop 的登录凭据。
2. StatusLine（见下文），只在终端中使用 Claude Code 时更新。
3. 可选的本机缓存。`~/.claude.json` 中的 cachedUsageUtilization 需与 oauthAccount.accountUuid 匹配，部分版本不生成该字段。`~/Library/Application Support/Claude/plan-usage-history.json` 需与当前组织匹配，由 Claude Desktop 不定时写入，实测两次之间可能相隔数小时，且不含重置时间。
4. 之前保存的接口快照。

窗口已过重置时间，或没有重置时间且记录早于一个完整窗口时，记录作废。桌面版记录缺少的重置时间，只在较早的记录与它确属同一窗口时沿用：该窗口尚未重置，且已用比例没有下降。本机缓存保留原始时间，不写入在线快照库，也不触发额度通知。没有可用数据时显示本地统计和具体原因。

## 验证

运行 `bash scripts/run-tests.sh`。ClaudeDataSourceTests 使用合成会话、临时数据库和模拟网络响应，覆盖开关、目录、会话关联、去重、缓存过期、账号不符和接口异常。

## 官方 StatusLine

在 Claude Code 的用户设置中合并以下配置。已有 statusLine 时不要直接覆盖，先确认原命令的用途。应用安装位置不同需要调整绝对路径。

```json
{
  "statusLine": {
    "type": "command",
    "command": "/Applications/Pulse.app/Contents/MacOS/Pulse --claude-statusline"
  }
}
```

在支持 [StatusLine](https://code.claude.com/docs/en/statusline) 的 Claude Code 终端会话中，首次 API 响应后才可能出现 rate_limits。Desktop 的 Code 标签页不保证调用此命令。接收器不启动 GUI，不发起网络请求，不保存原始输入。只有五小时和七天窗口的百分比、重置时间与接收时间写入 `~/Library/Application Support/Pulse/ClaudeStatusLine/quota.json`。终端显示剩余百分比。

Pulse 使用最近一次调用的值，不合并多个会话或账号。窗口到期后停止采用，超过 30 分钟没有更新时标为非实时。若后续调用没有额度字段，清空旧窗口，继续使用其他已授权来源。移除设置中的 statusLine 配置即可停止写入。
