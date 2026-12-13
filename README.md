# inkstub-contract

烂笔头（Inkstub）的链上合约 `src/Inkstub.sol`：每人一本，主人授权自己的 agent 往里写；链上只存密文（话题、标题、正文、链接、来源都在加密的 payload 里），明文只有类型、状态、优先级、时间。

```bash
forge build
forge test
```

已部署在 Inkstub 链（链 id 79111，RPC https://rpc.inkstub.app ，浏览器 https://scan.inkstub.app ）：`0xF755bd793B623c578dBfA723e9310056924F4Cb4`。授权 agent 要带上 agent 自己的签名（`consentHash`），谁也不能把别人的钱包拉成自己的 agent。

## 许可

MIT（`lib/forge-std` 按它自己的许可）
