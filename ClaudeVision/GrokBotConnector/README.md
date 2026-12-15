# VisionClaude ↔ Existing Grok Bot

Talk to a named Grok Bot from Meta glasses through **VisionClaude only** (no second glasses app).

```
Glasses → VisionClaude (“Hey Jarvis, ask my bot …”)
  → webhook routine on your Grok Bot
  → Bot calls openvision_reply on this Mac tunnel
  → VisionClaude speaks the answer
```

Keep action approvals on. Use only with your own trusted bot. Anyone nearby may hear a reply or trigger a request.

## Setup

1. Double-click **Start test.command**. Each restart creates a new Cloudflare hostname — use the latest URL everywhere.
2. In Grok Bot on Mac: **Connect apps → Add a custom connector**. Name it `OpenVision`. HTTP URL = tunnel address ending in `/mcp`. Add the Authorization header via **Copy Authorization.command** (includes `Bearer`). Give the bot access to `openvision_reply`.
3. Review **Grok Bot setup.txt**, send it to the intended bot, and create a **read-only** webhook routine. Copy the routine POST URL and key.
4. On iPhone: VisionClaude → Settings → **Existing Grok Bot**. Paste webhook URL, key, and the tunnel **base** URL (not `/mcp`). Save and enable, then **Test saved connection**.
5. With glasses connected to VisionClaude: “Hey Jarvis, ask my bot to summarize my latest unread email.”

The relay runs about two hours or until logout. **Stop test.command** ends it early. After a restart, update both the Grok Bot MCP URL and the VisionClaude tunnel field.

Docs: [Custom connectors](https://docs.grok.com/grok-bot/computer-and-apps) · [Webhook triggers](https://docs.grok.com/grok-bot/routine-triggers)

Compatible with the OpenVision connector protocol (`openvision_reply`, health service `OpenVision`) so an existing bot setup keeps working.
