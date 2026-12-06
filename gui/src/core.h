/* NetOptimize GUI - C ABI of the Rust core (netopt_core.dll).
 * All strings are UTF-8. Functions returning int use 0 for success.
 * Output buffers are NUL-terminated and truncated on a UTF-8 boundary. */
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/* Root folder that contains NetOptimize.ps1 (UTF-8, no trailing slash). */
int  no_init(const char* root_utf8);

/* Writes "3.1.1" (core version). */
int  no_version(char* out, int cap);

/* 1 when the process token is a member of the Administrators group. */
int  no_is_admin(void);

/* One adapter per line:
 *   ifindex \t name \t description \t status \t linkspeed */
int  no_adapters(char* out, int cap);

/* key \t value lines for one adapter; ends with "end \t 1".
 * keys: name desc status mac speed ip mask origin gw dns mtu admin
 *       ssid signal channel */
int  no_adapter_info(int ifindex, char* out, int cap);

/* DNS: set primary (+ optional secondary) or return to DHCP. */
int  no_set_dns(int ifindex, const char* primary, const char* secondary,
                char* out, int cap);
int  no_reset_dns(int ifindex, char* out, int cap);

/* MTU for IPv4 (576..9000). no_reset_mtu sets 1500. */
int  no_set_mtu(int ifindex, int mtu, char* out, int cap);
int  no_reset_mtu(int ifindex, char* out, int cap);

/* Adapter up/down. */
int  no_adapter_enable(int ifindex, int enable, char* out, int cap);

/* IPv4 configuration. */
int  no_static_ip(int ifindex, const char* ip, int prefix, const char* gateway,
                  char* out, int cap);
int  no_dhcp_ip(int ifindex, char* out, int cap);

/* DHCP renew (all adapters) and DNS cache flush. */
int  no_renew(char* out, int cap);
int  no_flush_dns(char* out, int cap);

/* Native ICMP. On success writes:
 *   ok \t min \t avg \t max \t jitter \t p95 \t loss% \t sent \t ip
 * On failure: err \t <code> [\t ip] */
int  no_ping(const char* host, int count, char* out, int cap);

/* Runs NetOptimize.ps1 with newline-separated arguments (one per line),
 * captures combined stdout/stderr and waits up to 240 s.
 * Example args string: "-Action\nfinetune" */
int  no_run_ps(const char* args_nl, char* out, int cap);

/* Local NetBoost server.
 * action: "start" | "stop" | "status"
 * Writes: state \t up|down|stale \t pid \t port \t started [\t msg] */
int  no_server(const char* action, char* out, int cap);

/* Timer resolution. on=1 raises it to 0.5 ms, on=0 restores.
 * Writes current resolution in 100 ns units. */
int  no_timer(int on, char* out, int cap);
int  no_timer_query(char* out, int cap);

#ifdef __cplusplus
}
#endif
