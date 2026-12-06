# API end-to-end checks

Run against the local stack (`docker compose up -d`). Each script creates a throwaway "ZZ Test"
organization with its own users, exercises the API over HTTPS through Caddy, prints one line per
check, and deletes everything it made, even when a check fails. Your own data is not touched.

```bash
./tests/e2e/users.sh       # invites, roles, last-owner rule, password reset links
./tests/e2e/inventory.sh   # buying cars, books, price history, cost visibility by role, VIN lookup
./tests/e2e/photos.sh      # upload, upright + metadata stripped, roles, order, delete
./tests/e2e/deals.sh       # customers, cash + financed deals, sale posted to the books, floorplan payoff
```

Sign-in is rate-limited to 5 tries a minute: wait a minute between runs.
