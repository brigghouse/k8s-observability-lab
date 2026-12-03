# Runbook: IncidentApiLoginFailuresHigh

**Alert (warning, security):** more than 1 failed login per second across the service for 5 minutes. Needs `metrics.enabled=true` and the app's `incident_api_login_failures_total` counter.

This is a security signal first and a reliability signal second: sustained failures usually mean password spraying or credential stuffing.

## Check

1. Who is failing? The API writes every failed login to its audit log with the username and client IP. As an admin:
   ```bash
   curl -s localhost:8000/audit?limit=200 -H "Authorization: Bearer $ADMIN_TOKEN" \
     | jq -r '.[] | select(.action=="login.fail") | "\(.actor) \(.target)"' | sort | uniq -c | sort -rn | head
   ```
   Many usernames from few IPs: spraying. One username from many IPs: targeted stuffing.
2. Behind an ingress, the client IP the app sees is the ingress pod unless forwarded headers are trusted. Check the ingress controller's access log for the real source addresses.
3. Is anyone succeeding? Look for `login.ok` for the targeted usernames from the same sources.

## Respond

- Block or rate-limit the sources at the ingress or WAF.
- If any targeted account logged in from a suspicious source: disable it (admin), rotate `SECRET_KEY` to invalidate all tokens, and open a security incident.
- The app's own throttle is per instance and in memory (see README Limits); it slows attackers but is reset by restarts.
