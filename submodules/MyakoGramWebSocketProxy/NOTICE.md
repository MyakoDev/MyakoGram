# MyakoGram local WebSocket transport

Protocol helpers (`AesCtr`, `Handshake`, `MsgSplitter`, protocol constants) are
adapted from [MushroomSquad/tg-ws-proxy-ios](https://github.com/MushroomSquad/tg-ws-proxy-ios/tree/8569bc6c35a5637dab52c1d152e86d311a4736da),
which credits [Flowseal/tg-ws-proxy](https://github.com/Flowseal/tg-ws-proxy/tree/3fc8b9ee984fc36f52d59b2323735dc8d681864d).
Their MIT copyright and permission notice is preserved in LICENSE.

This integration uses a loopback-only MTProto listener and the system
URLSessionWebSocketTask transport to Telegram's official WebSocket endpoints.
It does not include upstream's certificate-verification bypass, raw HTTP/TLS
implementation, Cloudflare workers, domain-list downloads, connection pools,
third-party apps or packet-tunnel extension. Only outer transport obfuscation is
translated; Telegram message/call encryption is unchanged.

The upstream iOS package targets iOS 16. The integration uses callback APIs
available in iOS 13, matching MyakoGram's deployment target. It is not a drop-in
copy of that package. Packet alignment, bounds, lifecycle and resource limits
are checked separately. No dependency/toolchain versions are changed.

iOS can suspend the application in the background. The listener stops on
backgrounding and restarts in the foreground with a fresh local port/secret.
There is no always-on background guarantee. The bridge does not carry WebRTC
media, enable APNs or grant signing capabilities. An HTTP 101/TLS test from a
computer does not establish that the iPhone's network permits the same route.

Device checks: enable the built-in proxy; test text, media and multiple DCs;
interrupt Wi-Fi/mobile data and restore it; background/foreground the app;
test fallback and full disable; verify other logged-in accounts and AltStore
updates. Monitor memory and battery. No message content, transport keys,
local secret or API credentials are logged by this module.
