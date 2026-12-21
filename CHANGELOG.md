# Changelog

## 0.2.2

- **Faster checks after a settings restart.** On a one-hop TCP route, Manager asks for signed status when the connection returns. It checks every two seconds for the first minute, then every five seconds for the second minute and every ten seconds thereafter. Radio and relayed routes retain the previous retry schedule. Settings still require a matching trial, readback and confirmation.
- **Clearer progress.** The app shows elapsed time and distinguishes TCP reconnection from waiting for a signed response.

### Restart benchmark

Two isolated Reticulum processes exchanged signed settings messages over loopback TCP. The simulated node closed its client socket one second after acknowledging the change. The listener stayed available for the automatic reconnect. Both versions ran with the same dependencies and included the initial five-second restart delay.

| Elapsed from receipt of the restart acknowledgement | 0.2.1 | 0.2.2 |
| --- | ---: | ---: |
| Start of settings readback | 20.07 s | 6.03 s |
| Confirmation received | 20.08 s | 6.04 s |

These are single-run measurements of the loopback scenario in `Engine/test_engine.py`. Hardware boot time, network recovery and radio airtime vary.
