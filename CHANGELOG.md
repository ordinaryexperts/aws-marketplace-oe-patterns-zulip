# Unreleased

* Upgrade oe-patterns-cdk-common 4.11.0 -> 4.12.0. Deleting the stack now schedules the `<stack name>/instance/credentials` secret (SES SMTP credentials) for deletion with a 7-day recovery window; before, it was left behind. To keep it, restore it within 7 days with `aws secretsmanager restore-secret --secret-id <stack name>/instance/credentials`. Stack updates never delete it. No other resource changes.
* aws-marketplace-utilities provisioning scripts 1.15.0 -> 1.16.1: the AMI no longer contains qemu (`qemu-utils` and the `cloud-image-utils` / `cloud-utils` / `cloud-initramfs-growroot` packages that pulled it in). Root volume growth still works through cloud-init.
* devenv image 2.8.7 -> 2.8.9 (build and publish tooling only; no change to the deployed stack)
* `make update-common` fetches common.mk from aws-marketplace-utilities 1.16.1

# 3.1.0

* The ALB health check now uses Zulip's own `/health` endpoint instead of `/elb-check`. `/elb-check` was a static nginx response added before Zulip started, so a new or replacement instance was marked healthy and given traffic while Zulip was still starting and returning errors. `/health` is answered by Django and checks PostgreSQL, RabbitMQ, Redis and memcached
* With `EnableIncomingEmail` set to `true` (the default), the NLB's health check of the ALB now checks the ALB itself: the ALB answers `/oe-patterns-nlb-health-check` with a fixed `200`. The NLB has only the ALB as its web target, and a check that went through to Zulip marked the ALB unhealthy whenever its instance was (e.g. during an instance replacement), and the NLB then stopped forwarding web traffic altogether, even though the ALB could still serve it
* Zulip is now configured to trust the load balancers in front of it (`[loadbalancer] ips` in `/etc/zulip/zulip.conf`, set to the VPC CIDR at boot), as [Zulip's reverse-proxy docs](https://zulip.readthedocs.io/en/latest/production/reverse-proxies.html) require. This is what lets the ALB reach `/health`, and Zulip now sees and logs the real client IP (from `X-Forwarded-For`) instead of the ALB's, which also makes per-IP rate limiting apply per client. User data now edits the AMI's `zulip.conf` instead of replacing it, and runs `zulip-puppet-apply` to apply it
* The CloudFormation creation signal is now sent only after `/health` returns 200 and the home page renders
  * **Upgrading an existing stack: expect about 2 minutes of intermittent errors; consider a maintenance window.** The update switches the ALB's health check to `/health` before the old instance is replaced, and the old instance (built before this change) can't answer it, so about a minute into the update both the old and the new, still-starting instance are unhealthy, and the ALB spreads requests over both until the new instance is up. In our test (`m5.large`, small organization, `EnableIncomingEmail` set to `true`), from about 20 seconds until about 2 minutes 15 seconds into the update roughly a third of requests failed (`502` or a timeout) and the rest succeeded; there was no full outage, no data was lost and the update completed. This happens only on the update to this version; from then on, a replacement instance only takes traffic once Zulip is up
* User data now substitutes each stack value once, and no longer repeats the CloudWatch agent setup (already done by oe-patterns-cdk-common's prepended script) or carries Zulip's template comments into the generated `settings.py`. EC2 limits user data to 16 KiB after CloudFormation's substitutions, and with a long stack name, hostname, admin email or Sentry DSN the user data could exceed it and the stack would fail to create; a unit test now checks the worst case
* Upgrade aws-marketplace-utilities provisioning scripts 1.13.0 -> 1.15.0
* Bump versioned AMI parameter to `AsgAmiIdv310`

# 3.0.0

* Upgrade Zulip from 12.7 to 13.5 (a new major version; see the [Zulip 13.0 release notes](https://zulip.readthedocs.io/en/latest/overview/changelog.html#zulip-server-13-0))
  * Security: 13.3 to 13.5 carry the same fixes as 12.5 to 12.7 (GHSA-f7qf-999g-f6h9, GHSA-6c7c-7xjc-qm48, GHSA-m6r3-3498-4vwm, GHSA-fm99-v63h-q6wv, GHSA-gfjf-c5f3-846x, the Camo bypasses, and `meteorjson` replacing `orjson`)
  * **Upgrading an existing stack:** take a manual snapshot of the Aurora cluster first (RDS console, or `aws rds create-db-cluster-snapshot`). A failed or rolled-back update can leave the database partly migrated, and the snapshot is the only way back to 12.7. Then update the stack with the 3.0.0 template. CloudFormation starts a new Zulip 13.5 instance, which runs the database migrations on first boot while the old 12.7 instance keeps serving, and removes the old instance once the new one is healthy. In our test (a small organization), the update took 10 minutes, about 3 of them for the new instance, and the site answered every request (sampled every 5 seconds). On large organizations, Zulip 13.0 rebuilds four indexes on the message table (migrations `0808`/`0809`). This takes longer, and while it runs the database needs free storage for a second copy of those indexes. The pattern now sets `MIGRATIONS_ADD_REMOVE_INDEXES_CONCURRENTLY = True`, so these index builds don't lock the message table while the old instance is still serving. Run the update in a maintenance window anyway.
  * The Heroku integration now only accepts Heroku app webhooks; legacy deploy hooks must be set up again
  * `<time:...>` message syntax now only accepts ISO 8601 timestamps
  * The `MAX_BULK_NEW_SUBSCRIPTION_MESSAGES` setting is renamed to `MAX_BULK_SUBSCRIPTION_MESSAGES`. The pattern doesn't set it, and `/etc/zulip/settings.py` is regenerated on every new instance, so there is nothing to change
* Security: `/etc/zulip/zulip-secrets.conf` was world-readable (0644). It is now `zulip:zulip` 0640, matching Zulip's own installer. The credential files under `/opt/oe/patterns/` (database, RabbitMQ and instance secrets) are now root-only (0600, directory 0700). Existing stacks get the fix when the update replaces the instance
* Upgrade oe-patterns-cdk-common 4.8.0 -> 4.11.0. The ASG system log group (boot and OS logs: cloud-init, syslog, auth.log) now keeps logs for 90 days instead of 2 years; on stack update, CloudWatch expires events older than 90 days. The app log group still keeps 2 years
* Upgrade aws-marketplace-utilities provisioning scripts 1.11.0 -> 1.13.0
* Bump versioned AMI parameter to `AsgAmiIdv300`

# 2.2.0

* Base image is now Debian 13 (trixie) instead of Ubuntu 24.04: Debian provides free security updates for the full package set
* The default SSH user is now `admin` (was `ubuntu`)
* Upgrade Zulip from 12.1 to 12.7
  * Security: 12.5 fixes arbitrary file read/append/delete on local-disk upload storage, which this pattern uses (GHSA-f7qf-999g-f6h9), and cross-organization file access via resumable uploads (GHSA-6c7c-7xjc-qm48). 12.6 fixes unauthenticated file deletion (GHSA-m6r3-3498-4vwm), Camo proxy bypasses, stale file access after message edits, and OIDC logins accepting unverified emails. 12.7 replaces `orjson` with `meteorjson` for several heap buffer overflow CVEs.
  * Database migrations run at boot via `initialize-database` (`manage.py migrate`) as before.
* Remove the dead postfix configuration from `user_data.sh`. Since Zulip 10, the `zulip::local_mailserver` Puppet class removes postfix and runs Zulip's own SMTP server (`zulip-email-server`) for the incoming email gateway, so the postfix `sed` edits failed on every boot. The snakeoil certificate that server uses for STARTTLS is still regenerated per instance.
* Upgrade oe-patterns-cdk-common 4.5.2 -> 4.8.0: Aurora PostgreSQL 15.13 -> 15.19 (15.13 reaches end of standard support 2026-12-31). The stack update upgrades the cluster in place; the database is offline for a few minutes, so run it in a maintenance window.
* Fix a first-boot race where Zulip's Redis host could be empty: CloudFormation can create the launch template before the ElastiCache cluster has an endpoint. Each instance now looks the Redis endpoint up at boot (waits up to 5 minutes). The ASG creation timeout goes from 30 to 35 minutes to cover the wait.
* Fix the NLB HTTPS (443) target group health check: it now health-checks the ALB over HTTPS (`/elb-check`), so it reports healthy instead of relying on fail-open routing. Applies when `EnableIncomingEmail` is `true` (the default).
* devenv 2.8.3 -> 2.8.7
* Bump versioned AMI parameter to `AsgAmiIdv220`

# 2.1.1

* Bump default/minimum `AsgInstanceType` from `t3.medium` to `t3.large`; `t3.medium` reliably OOM-crash-loops under Zulip's worker processes (uwsgi, Tornado, ~15 queue workers), so `medium` is now excluded alongside `nano`/`micro`/`small`
* Bump versioned AMI parameter to `AsgAmiIdv211` (AMI unchanged from 2.1.0)

# 2.1.0

* Upgrade to Zulip version 12.1
* Bump versioned AMI parameter to `AsgAmiIdv210`
* Fix `docker-compose.yml` not forwarding `TEST_BASE_URL`/`TEST_STACK_NAME` into the devenv container, so `test/integration` overrides documented in its README actually work

# 2.0.0

* Upgrade to Zulip version 12.0
* Bump versioned AMI parameter to `AsgAmiIdv200`
* Add `test/integration/` pytest suite (health + SSM-driven realm bootstrap + REST API workflow)
* Bump `common.mk` pin to 1.9.4
* Rebrand AWS Marketplace listing to "Zulip on AWS by FOSSonCloud" with new FOSSonCloud logo
* Flatten Marketplace pricing to $0.02/hr across all instance dimensions

# 1.3.0

* Upgrade base OS to Ubuntu 24.04
* Upgrade to Zulip version 11.6
* Upgrade to OE Common Constructs 4.5.1
* Upgrade to CDK 2.225.0
* Upgrade to OE Utilities 1.9.2
* Upgrade to OE devenv 2.8.3
* Adopt versioned AMI parameter (`AsgAmiIdv130`)

# 1.2.0

* Add LICENSE file
* Upgrade to Zulip version 9.4
* Upgrade to OE Common Constructs 4.1.9
* Upgrade to CDK 2.120.0
* Upgrade to OE Utilities 1.6.0
* Upgrade to OE devenv 2.5.3
* Add TaskCat test
* Add GitHub Actions for TaskCat

# 1.1.0

* Fix issue with ALB when no existing VPC given
* Fix issue with avatar bucket when provided
* Upgrade to Zulip version 7.5

# 1.0.0

* GIPHY integration
* Zulip push notification integration
* Fix full text search
* Fix issue with NLB dependency during deletion
* Initial development
