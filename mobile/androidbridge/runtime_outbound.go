package androidbridge

import (
	"net"

	"xraykeeper/internal/clientcfg"
)

// configureRuntimeOutbound enables UDP/443 for Vision in the runtime only.
// Xray normalizes the flow before sending it to the server.
func configureRuntimeOutbound(cfg clientcfg.Config, ip net.IP) int {
	outbound := cfg.Outbounds[0]
	remote := outbound["settings"].(map[string]any)
	remote["address"] = ip.String()
	stream := outbound["streamSettings"].(map[string]any)
	security := stream["security"]
	if stream["network"] == "tcp" && (security == "tls" || security == "reality") && remote["flow"] == "xtls-rprx-vision" {
		remote["flow"] = "xtls-rprx-vision-udp443"
	}
	return remote["port"].(int)
}
