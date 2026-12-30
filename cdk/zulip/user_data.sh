#!/bin/bash

# aws cloudwatch
sed -i 's/ASG_APP_LOG_GROUP_PLACEHOLDER/${AsgAppLogGroup}/g' /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
sed -i 's/ASG_SYSTEM_LOG_GROUP_PLACEHOLDER/${AsgSystemLogGroup}/g' /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
systemctl enable amazon-cloudwatch-agent
systemctl start amazon-cloudwatch-agent

# reprovision if access key is rotated
# access key serial: ${SesInstanceUserAccessKeySerial}

# Everything below writes credentials (/opt/oe/patterns/*.json, /root/.pgpass,
# /etc/zulip/zulip-secrets.conf): create files root-only by default.
umask 077
mkdir -p /opt/oe/patterns
chmod 700 /opt/oe/patterns

# secretsmanager
SECRET_ARN="${DbSecretArn}"
echo $SECRET_ARN > /opt/oe/patterns/secret-arn.txt
SECRET_NAME=$(aws secretsmanager list-secrets --query "SecretList[?ARN=='$SECRET_ARN'].Name" --output text)
echo $SECRET_NAME > /opt/oe/patterns/secret-name.txt

aws ssm get-parameter \
    --name "/aws/reference/secretsmanager/$SECRET_NAME" \
    --with-decryption \
    --query Parameter.Value \
| jq -r . > /opt/oe/patterns/secret.json

DB_PASSWORD=$(cat /opt/oe/patterns/secret.json | jq -r .password)
DB_USERNAME=$(cat /opt/oe/patterns/secret.json | jq -r .username)

RABBITMQ_SECRET_ARN="${RabbitMQSecretArn}"
echo $RABBITMQ_SECRET_ARN > /opt/oe/patterns/rabbitmq-secret-arn.txt
RABBITMQ_SECRET_NAME=$(aws secretsmanager list-secrets --query "SecretList[?ARN=='$RABBITMQ_SECRET_ARN'].Name" --output text)
echo $RABBITMQ_SECRET_NAME > /opt/oe/patterns/rabbitmq-secret-name.txt

aws ssm get-parameter \
    --name "/aws/reference/secretsmanager/$RABBITMQ_SECRET_NAME" \
    --with-decryption \
    --query Parameter.Value \
| jq -r . > /opt/oe/patterns/rabbitmq_secret.json

RABBITMQ_PASSWORD=$(cat /opt/oe/patterns/rabbitmq_secret.json | jq -r .password)
RABBITMQ_USERNAME=$(cat /opt/oe/patterns/rabbitmq_secret.json | jq -r .username)
RABBITMQ_ID=$(echo "${RabbitMQBroker.Arn}" | awk -F: '{print $NF}')
# AWS moved Amazon MQ endpoints from .amazonaws.com to .on.aws; derive the real host from DescribeBroker
RABBITMQ_HOST=$(aws mq describe-broker --broker-id "$RABBITMQ_ID" --region ${AWS::Region} \
    --query 'BrokerInstances[0].Endpoints[0]' --output text \
  | sed -E 's|^amqps?://||; s|:[0-9]+$||')

# Redis endpoint lookup (exports REDIS_HOST / REDIS_PORT); replaced at synth time
# REDIS_ENDPOINT_WAIT

/root/check-secrets.py ${AWS::Region} ${InstanceSecretName}

aws ssm get-parameter \
    --name "/aws/reference/secretsmanager/${InstanceSecretName}" \
    --with-decryption \
    --query Parameter.Value \
| jq -r . > /opt/oe/patterns/instance.json

ACCESS_KEY_ID=$(cat /opt/oe/patterns/instance.json | jq -r .access_key_id)
AVATAR_SALT=$(cat /opt/oe/patterns/instance.json | jq -r .avatar_salt)
CAMO_KEY=$(cat /opt/oe/patterns/instance.json | jq -r .camo_key)
SECRET_ACCESS_KEY=$(cat /opt/oe/patterns/instance.json | jq -r .secret_access_key)
SECRET_KEY=$(cat /opt/oe/patterns/instance.json | jq -r .secret_key)
SHARED_SECRET=$(cat /opt/oe/patterns/instance.json | jq -r .shared_secret)
SMTP_PASSWORD=$(cat /opt/oe/patterns/instance.json | jq -r .smtp_password)
ZULIP_ORG_ID=$(cat /opt/oe/patterns/instance.json | jq -r .zulip_org_id)
ZULIP_ORG_KEY=$(cat /opt/oe/patterns/instance.json | jq -r .zulip_org_key)

# zulip.conf and settings.py hold no secrets; Zulip's Puppet manifest makes them 0644
umask 022
# Edit the zulip.conf the AMI was installed with rather than replacing it:
# zulip-puppet-apply runs below, and it must keep the AMI's puppet_classes
# (app_frontend, local_mailserver, process_fts_updates) and PostgreSQL version.
crudini --set /etc/zulip/zulip.conf postgresql missing_dictionaries true
# The ALB (and, with incoming email, the NLB health-checking it) reaches
# nginx from private addresses in this VPC. Listing the VPC CIDR(s) as
# Zulip's load balancers lets Zulip's /health endpoint answer them (nginx
# otherwise only allows 127.0.0.1) and makes Zulip trust their
# X-Forwarded-For/-Proto headers, as Zulip's reverse-proxy docs require.
IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
MAC=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/mac)
VPC_CIDRS=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" "http://169.254.169.254/latest/meta-data/network/interfaces/macs/$MAC/vpc-ipv4-cidr-blocks" | paste -sd, -)
crudini --set /etc/zulip/zulip.conf loadbalancer ips "$VPC_CIDRS"

cp /etc/zulip/settings.py /etc/zulip/settings.py.orig
cat <<EOF > /etc/zulip/settings.py
from typing import Any, Dict, Tuple

from .config import get_secret

ZULIP_ADMINISTRATOR = "zulip@${HostedZoneName}"
EXTERNAL_HOST = "${Hostname}"
ALLOWED_HOSTS = ["*"]

EMAIL_HOST = "email-smtp.${AWS::Region}.amazonaws.com"
EMAIL_HOST_USER = "$ACCESS_KEY_ID"
EMAIL_USE_TLS = True
EMAIL_PORT = 587

EMAIL_GATEWAY_PATTERN = ""
EMAIL_GATEWAY_LOGIN = ""
EMAIL_GATEWAY_IMAP_SERVER = ""
EMAIL_GATEWAY_IMAP_PORT = 993
EMAIL_GATEWAY_IMAP_FOLDER = "INBOX"

AUTHENTICATION_BACKENDS: Tuple[str, ...] = (
    "zproject.backends.EmailAuthBackend",  # Email and password; just requires SMTP setup
)

REMOTE_POSTGRES_HOST = "${DbCluster.Endpoint.Address}"

RABBITMQ_HOST = "$RABBITMQ_HOST"
RABBITMQ_PORT = 5671
RABBITMQ_USE_TLS = True
## To use another RabbitMQ user than the default "zulip", set RABBITMQ_USERNAME here.
RABBITMQ_USERNAME = "$RABBITMQ_USERNAME"

REDIS_HOST = "$REDIS_HOST"
REDIS_PORT = $REDIS_PORT

MEMCACHED_LOCATION = "127.0.0.1:11211"
## To authenticate to memcached, set memcached_password in zulip-secrets.conf,
## and optionally change the default username "zulip@localhost" here.
# MEMCACHED_USERNAME = "zulip@localhost"

## Controls whether session cookies expire when the browser closes
SESSION_EXPIRE_AT_BROWSER_CLOSE = False

## Session cookie expiry in seconds after the last page load
SESSION_COOKIE_AGE = 60 * 60 * 24 * 7 * 2  # 2 weeks

## Controls whether or not Zulip will parse links starting with
## "file:///" as a hyperlink (useful if you have e.g. an NFS share).
ENABLE_FILE_LINKS = False

## By default, files uploaded by users and profile pictures are stored
## directly on the Zulip server.  You can configure files being instead
## stored in Amazon S3 or another scalable data store here.  See docs at:
##
##   https://zulip.readthedocs.io/en/latest/production/upload-backends.html
##
## If you change LOCAL_UPLOADS_DIR to a different path, you will also
## need to manually edit Zulip's nginx configuration to use the new
## path.  For that reason, we recommend replacing /home/zulip/uploads
## with a symlink instead of changing LOCAL_UPLOADS_DIR.
# LOCAL_UPLOADS_DIR = "/home/zulip/uploads"
S3_AUTH_UPLOADS_BUCKET = "${AssetsBucketName}"
S3_AVATAR_BUCKET = "${AvatarsBucketName}"
S3_REGION = "${AWS::Region}"
# S3_ENDPOINT_URL = None
# S3_SKIP_PROXY = True

MAX_FILE_UPLOAD_SIZE = 25
NAME_CHANGES_DISABLED = False
AVATAR_CHANGES_DISABLED = False
ENABLE_GRAVATAR = True

# GIPHY_API_KEY = "<Your API key from GIPHY>"
# PUSH_NOTIFICATION_BOUNCER_URL = ""
# SENTRY_DSN = ""

## The default CAMO_URI of "/external_content/" is served by the camo
## setup in the default Zulip nginx configuration.  Setting CAMO_URI
## to "" will disable the Camo integration.
CAMO_URI = ""

## Stack updates replace the instance: the new instance runs the database
## migrations while the old one is still serving. Build and drop indexes
## CONCURRENTLY so those migrations (e.g. Zulip 13.0's zerver_message topic
## index rebuilds) don't lock tables the running server writes to.
MIGRATIONS_ADD_REMOVE_INDEXES_CONCURRENTLY = True
EOF
if [ -n "${AdminEmail}" ]; then
    sed -i 's|ZULIP_ADMINISTRATOR = .*|ZULIP_ADMINISTRATOR = "${AdminEmail}"|' /etc/zulip/settings.py
fi
if [ -n "${GiphyApiKey}" ]; then
    sed -i 's|# GIPHY_API_KEY = .*|GIPHY_API_KEY = "${GiphyApiKey}"|' /etc/zulip/settings.py
fi
if [ -n "${SentryDsn}" ]; then
    sed -i 's|# SENTRY_DSN = .*|SENTRY_DSN = "${SentryDsn}"|' /etc/zulip/settings.py
fi
if [ "${EnableIncomingEmail}" == "true" ]; then
    sed -i 's|EMAIL_GATEWAY_PATTERN = .*|EMAIL_GATEWAY_PATTERN = "%s@${Hostname}"|' /etc/zulip/settings.py
fi
if [ "${EnableMobilePushNotifications}" == "true" ]; then
    sed -i 's|# PUSH_NOTIFICATION_BOUNCER_URL = .*|PUSH_NOTIFICATION_BOUNCER_URL = "https://push.zulipchat.com"|' /etc/zulip/settings.py
fi

# owner, group and mode match Zulip's Puppet manifest (zulip::profile::base);
# create the file with them before writing any secret into it
umask 077
install -m 0640 -o zulip -g zulip /dev/null /etc/zulip/zulip-secrets.conf
cat <<EOF > /etc/zulip/zulip-secrets.conf
[secrets]
avatar_salt = $AVATAR_SALT
rabbitmq_password = $RABBITMQ_PASSWORD
email_password = $SMTP_PASSWORD
shared_secret = $SHARED_SECRET
secret_key = $SECRET_KEY
camo_key = $CAMO_KEY
# memcached_password = ""
# redis_password = ""
s3_key = $ACCESS_KEY_ID
s3_secret_key = $SECRET_ACCESS_KEY
zulip_org_key = $ZULIP_ORG_KEY
zulip_org_id = $ZULIP_ORG_ID
postgres_password = $DB_PASSWORD
EOF

echo "${DbCluster.Endpoint.Address}:5432:zulip:zulip:$DB_PASSWORD" > /root/.pgpass
psql -U zulip -h ${DbCluster.Endpoint.Address} -d zulip -c "ALTER ROLE zulip SET search_path TO zulip,public"
psql -U zulip -h ${DbCluster.Endpoint.Address} -d zulip -c "CREATE SCHEMA IF NOT EXISTS zulip AUTHORIZATION zulip"
rm /root/.pgpass
umask 022

# incoming email: since Zulip 10, zulip::local_mailserver runs Zulip's own
# SMTP server (supervisor program zulip-email-server, port 25) and removes
# postfix; it uses EMAIL_GATEWAY_PATTERN above and the snakeoil cert for
# STARTTLS. Regenerate the cert per instance rather than sharing the
# AMI-baked key.
/usr/sbin/make-ssl-cert generate-default-snakeoil --force-overwrite

su zulip -c '/home/zulip/deployments/current/scripts/setup/initialize-database'

# Apply the zulip.conf changes above (Zulip's nginx /health access list,
# trusted proxies); this also (re)starts nginx and supervisor.
/home/zulip/deployments/current/scripts/zulip-puppet-apply -f
success=$?

# turn on supervisor
systemctl enable supervisor
systemctl start supervisor
if [ "$success" -eq 0 ]; then
  systemctl is-active --quiet supervisor
  success=$?
fi

HOST_ENTRY="${Hostname}"
# this is needed if service isn't publicly available
if ! grep -q "127.0.0.1.*$HOST_ENTRY" /etc/hosts; then
    sed -i "/127.0.0.1/s/$/ $HOST_ENTRY/" /etc/hosts
fi

# Signal CloudFormation only once Zulip itself serves: /health (the ALB's
# health check) goes through nginx to Django and checks PostgreSQL,
# RabbitMQ, Redis and memcached; the home page must also render, by
# redirecting to /login/ or, before the first organization exists, with
# Zulip's own "No organization found" page.
HEALTH_URL="https://127.0.0.1/health"
URL="https://${Hostname}"
TIMEOUT=15
MAX_RETRIES=40

if [ "$success" -eq 0 ]; then
  success=1
  for ((i=1; i<=MAX_RETRIES; i++)); do
    HEALTH_CODE=$(curl -s --insecure --max-time "$TIMEOUT" -o /dev/null -w "%{http_code}" "$HEALTH_URL")
    if [ "$HEALTH_CODE" = "200" ]; then
      # Capture headers, body, and status code in one request
      RESPONSE=$(curl -s --insecure --max-time "$TIMEOUT" -D - -w "||%{http_code}" "$URL")
      HTTP_CODE="${!RESPONSE##*||}"
      HTTP_DATA="${!RESPONSE%||*}"  # includes headers + body

      if [ "$HTTP_CODE" = "200" ]; then
        echo "Zulip is healthy and $URL returned 200 OK"
        success=0
      elif [ "$HTTP_CODE" = "302" ] && echo "$HTTP_DATA" | grep -q -i "Location: .*\/login\/"; then
        echo "Zulip is healthy and $URL redirects to /login/"
        success=0
      elif [ "$HTTP_CODE" = "404" ] && echo "$HTTP_DATA" | grep -q "No organization found"; then
        echo "Zulip is healthy and $URL shows 'No organization found'"
        success=0
      fi
      [ "$success" -eq 0 ] && break
    fi

    echo "Attempt $i/$MAX_RETRIES: /health returned $HEALTH_CODE, $URL returned ${!HTTP_CODE:-not checked}; retrying in $TIMEOUT seconds..."
    HTTP_CODE=""
    sleep "$TIMEOUT"
  done

  if [ "$success" -ne 0 ]; then
    echo "Zulip did not become healthy after $MAX_RETRIES attempts."
  fi
else
  echo "zulip-puppet-apply or supervisor failed. Skipping health checks."
fi

cfn-signal --exit-code $success --stack ${AWS::StackName} --resource Asg --region ${AWS::Region}
