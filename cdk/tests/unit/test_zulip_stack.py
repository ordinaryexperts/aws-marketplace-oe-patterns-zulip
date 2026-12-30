import json

import aws_cdk as core
import pytest
import aws_cdk.assertions as assertions

from zulip.zulip_stack import ZulipStack


@pytest.fixture(scope="module")
def template():
    # synthesizing the stack is slow; every test only reads the template
    app = core.App()
    stack = ZulipStack(app, "zulip")
    return assertions.Template.from_stack(stack)


def _launch_template_user_data_body(t):
    lts = t.find_resources("AWS::EC2::LaunchTemplate")
    assert len(lts) == 1
    user_data = next(iter(lts.values()))["Properties"]["LaunchTemplateData"]["UserData"]
    return user_data["Fn::Base64"]["Fn::Sub"][0]


def _instance_role_statements(t):
    role = t.find_resources("AWS::IAM::Role")["AsgInstanceRole"]
    return [
        statement
        for policy in role["Properties"].get("Policies", [])
        for statement in policy["PolicyDocument"]["Statement"]
    ]


def _actions(statement):
    actions = statement["Action"]
    return actions if isinstance(actions, list) else [actions]


def test_user_data_looks_up_redis_endpoint_at_boot(template):
    # CloudFormation can create the launch template before the cache cluster
    # has an endpoint; ${RedisCluster.RedisEndpoint.Address} then resolves to
    # "" and Zulip boots with an empty REDIS_HOST.
    body = _launch_template_user_data_body(template)
    assert "describe-cache-clusters" in body
    assert "${RedisCluster.RedisEndpoint" not in body
    # on timeout it must fail the ASG's creation signal, not boot without Redis
    assert "--resource Asg " in body


def test_zulip_settings_use_looked_up_redis_endpoint(template):
    body = _launch_template_user_data_body(template)
    assert 'REDIS_HOST = "$REDIS_HOST"' in body
    assert 'REDIS_PORT = $REDIS_PORT' in body
    # the lookup must run before settings.py is written
    assert body.index("describe-cache-clusters") < body.index("cat <<EOF > /etc/zulip/settings.py")


def test_instance_role_can_describe_its_redis_cluster(template):
    statements = [
        s for s in _instance_role_statements(template)
        if "elasticache:DescribeCacheClusters" in _actions(s)
    ]
    assert len(statements) == 1
    assert statements[0]["Effect"] == "Allow"
    assert '{"Ref": "RedisCluster"}' in json.dumps(statements[0]["Resource"])


def test_asg_creation_policy_covers_redis_wait(template):
    # 30 minutes for the Zulip boot plus up to 5 minutes waiting for Redis
    asg = template.find_resources("AWS::AutoScaling::AutoScalingGroup")["Asg"]
    timeout = asg["CreationPolicy"]["ResourceSignal"]["Timeout"]
    assert timeout == "PT35M"


def test_nlb_https_target_group_health_checks_alb_over_https(template):
    # The NLB forwards 443 to the ALB's HTTPS listener. Left at the default,
    # an ALB-type target group health-checks over HTTP on the traffic port,
    # which can never pass against an HTTPS listener, so the target stayed
    # unhealthy and the NLB relied on fail-open routing.
    tgs = template.find_resources("AWS::ElasticLoadBalancingV2::TargetGroup")
    nlb_https = [
        tg["Properties"] for tg in tgs.values()
        if tg["Properties"].get("TargetType") == "alb" and tg["Properties"].get("Port") == 443
    ]
    assert len(nlb_https) == 1
    assert nlb_https[0].get("HealthCheckProtocol") == "HTTPS"
    assert nlb_https[0].get("HealthCheckPath") == "/oe-patterns-nlb-health-check"


def _nlb_health_check_rule(t):
    rules = t.find_resources("AWS::ElasticLoadBalancingV2::ListenerRule")
    return rules["NlbHealthCheckListenerRule"]


def test_nlb_health_check_is_answered_by_the_alb_itself(template):
    # The NLB's only web target is the ALB. When its health check went through
    # the ALB to Zulip's /health, the NLB marked the ALB unhealthy whenever the
    # instances were (e.g. while the ASG replaced the instance on update) and
    # stopped forwarding: every request timed out, although the ALB (failing
    # open) could still have served. The check must measure the ALB, so the
    # HTTPS listener answers the NLB's path with a fixed 200.
    rule = _nlb_health_check_rule(template)
    props = rule["Properties"]
    assert props["ListenerArn"] == {"Ref": "AlbHttpsListener"}
    assert props["Actions"] == [{
        "Type": "fixed-response",
        "FixedResponseConfig": {"StatusCode": "200", "ContentType": "text/plain", "MessageBody": "OK"},
    }]
    assert props["Conditions"] == [{
        "Field": "path-pattern",
        "PathPatternConfig": {"Values": ["/oe-patterns-nlb-health-check"]},
    }]
    # like the NLB it serves, it only exists with incoming email
    assert rule["Condition"] == "EnableIncomingEmailCondition"
    # on update, the rule exists before the NLB starts checking its path
    tg = template.find_resources("AWS::ElasticLoadBalancingV2::TargetGroup")["NlbHttpsTargetGroup"]
    assert "NlbHealthCheckListenerRule" in tg["DependsOn"]


def test_nlb_http_target_group_does_not_check_zulip(template):
    # The ALB's port 80 listener only redirects to HTTPS, so the NLB's
    # default HTTP check on port 80 is answered by the ALB, not by Zulip.
    tg = template.find_resources("AWS::ElasticLoadBalancingV2::TargetGroup")["NlbHttpTargetGroup"]["Properties"]
    assert tg["Port"] == 80 and tg["TargetType"] == "alb"
    assert tg.get("HealthCheckProtocol", "HTTP") == "HTTP"
    listener = template.find_resources("AWS::ElasticLoadBalancingV2::Listener")["AlbHttpListener"]["Properties"]
    assert [a["Type"] for a in listener["DefaultActions"]] == ["redirect"]


def test_settings_build_indexes_concurrently(template):
    # A stack update replaces the instance while the old one keeps serving, so
    # the new instance runs migrations against a live database. Zulip 13.0
    # stopped using CREATE/DROP INDEX CONCURRENTLY by default, which would lock
    # zerver_message while its topic indexes are rebuilt.
    body = _launch_template_user_data_body(template)
    settings = body[body.index("cat <<EOF > /etc/zulip/settings.py"):]
    settings = settings[:settings.index("\nEOF\n") + 1]
    assert "\nMIGRATIONS_ADD_REMOVE_INDEXES_CONCURRENTLY = True\n" in settings


def test_settings_do_not_use_removed_setting_names(template):
    # renamed in Zulip 13.0 to MAX_BULK_SUBSCRIPTION_MESSAGES
    body = _launch_template_user_data_body(template)
    assert "MAX_BULK_NEW_SUBSCRIPTION_MESSAGES" not in body


def test_zulip_secrets_file_is_not_world_readable(template):
    # Same owner/group/mode as Zulip's Puppet manifest (zulip::profile::base),
    # set before any secret is written into the file.
    body = _launch_template_user_data_body(template)
    install = "install -m 0640 -o zulip -g zulip /dev/null /etc/zulip/zulip-secrets.conf\n"
    write = "cat <<EOF > /etc/zulip/zulip-secrets.conf\n"
    assert body.count(write) == 1
    assert body.index(install) < body.index(write)
    assert body.rindex("umask 077", 0, body.index(write)) > body.rindex("umask 022", 0, body.index(write))


def test_credential_files_are_written_root_only(template):
    # /opt/oe/patterns/*.json and /root/.pgpass hold the DB, RabbitMQ and
    # instance credentials; the umask must be 077 before the first of them is
    # written and stay so until .pgpass is removed.
    body = _launch_template_user_data_body(template)
    first_write = body.index("> /opt/oe/patterns/")
    umask_077 = body.index("umask 077\n")
    assert umask_077 < first_write
    assert body.index("umask 022\n") > body.index("> /opt/oe/patterns/instance.json")
    pgpass = body.index("> /root/.pgpass")
    assert body.rindex("umask 077", 0, pgpass) > body.rindex("umask 022", 0, pgpass)
    assert body.index("rm /root/.pgpass") < body.index("umask 022", pgpass)
    assert "set -x" not in body


def test_alb_health_check_uses_zulip_health_endpoint(template):
    # /elb-check was a static nginx location added before Zulip started, so
    # new instances turned healthy while Django still returned errors.
    # Zulip's /health is served by Django and checks its backing services.
    tg = template.find_resources("AWS::ElasticLoadBalancingV2::TargetGroup")["AlbTargetGroup"]
    assert tg["Properties"]["HealthCheckPath"] == "/health"
    assert tg["Properties"]["Protocol"] == "HTTPS"
    assert "elb-check" not in json.dumps(template.to_json())


def test_zulip_trusts_vpc_load_balancers(template):
    # nginx only answers /health for 127.0.0.1 and zulip.conf's
    # [loadbalancer] ips; the ALB health-checks the instance by private IP.
    body = _launch_template_user_data_body(template)
    assert "vpc-ipv4-cidr-blocks" in body
    assert 'crudini --set /etc/zulip/zulip.conf loadbalancer ips "$VPC_CIDRS"' in body
    # keep the AMI's zulip.conf (puppet_classes include local_mailserver)
    assert "cat <<EOF > /etc/zulip/zulip.conf" not in body
    # the setting only takes effect once Puppet regenerates nginx's config
    assert body.index("loadbalancer ips") < body.index("scripts/zulip-puppet-apply -f")


def test_cfn_signal_waits_for_zulip_health(template):
    body = _launch_template_user_data_body(template)
    signal = body.index("cfn-signal --exit-code $success --stack ${AWS::StackName} --resource Asg")
    assert body.index('HEALTH_URL="https://127.0.0.1/health"') < signal
    # the health loop runs after Zulip is configured and started
    assert body.index("initialize-database") < body.index("zulip-puppet-apply -f") < body.index("HEALTH_URL=")
    # success is reset before the loop so a timeout fails the signal
    loop = body[body.index("HEALTH_URL="):signal]
    assert "success=1" in loop


def test_ami_parameter_is_versioned_for_this_release(template):
    # A new parameter name per release makes CloudFormation apply the new
    # AMI on stack update instead of reusing the previous version's value.
    params = template.to_json()["Parameters"]
    assert "AsgAmiIdv310" in params
    assert not [p for p in params if p.startswith("AsgAmiIdv") and p != "AsgAmiIdv310"]


# Longest value each user-data substitution can take: AWS and DNS limits,
# CloudFormation's generated names for a 128-character stack name, and
# generous lengths for free-form parameters.
_REGION, _STACK, _ACCOUNT = 14, 128, 12
_SECRET_ARN = len("arn:aws:secretsmanager:") + _REGION + 1 + _ACCOUNT + len(":secret:") + 200 + len("-XXXXXX")
_USER_DATA_MAX_LENGTHS = {
    "AWS::Region": _REGION,
    "AWS::StackName": _STACK,
    "AdminEmail": 254,
    "AsgAppLogGroup": _STACK + len("-AsgAppLogGroup-") + 12,
    "AsgSystemLogGroup": _STACK + len("-AsgSystemLogGroup-") + 12,
    "AsgReprovisionString": 64,
    "AssetsBucketName": 63,
    "AvatarsBucketName": 63,
    "DbCluster.Endpoint.Address": 63 + len(".cluster-") + 12 + 1 + _REGION + len(".rds.amazonaws.com"),
    "DbSecretArn": _SECRET_ARN,
    "RabbitMQSecretArn": _SECRET_ARN,
    "RabbitMQBroker.Arn": len("arn:aws:mq:") + _REGION + 1 + _ACCOUNT + len(":broker:") + 50 + len(":b-") + 36,
    "RedisCluster": 40,
    "EnableIncomingEmail": 5,
    "EnableMobilePushNotifications": 5,
    "GiphyApiKey": 64,
    "SentryDsn": 200,
    "HostedZoneName": 253,
    "Hostname": 253,
    "InstanceSecretName": _STACK + len("/instance/credentials"),
    "SesInstanceUserAccessKeySerial": 10,
}


def test_user_data_fits_the_ec2_16_kib_limit_in_the_worst_case(template):
    # EC2 rejects user data over 16384 bytes, counted after CloudFormation's
    # substitutions and before base64, so a stack with a long name, hostname or
    # Sentry DSN would fail to create its launch template. Fill every
    # substitution with its longest value; repeating a long one (instead of
    # setting a shell variable once) is what pushes the size over.
    import re
    body = _launch_template_user_data_body(template)
    names = re.findall(r"\$\{([^}!]*)\}", body)
    unknown = sorted(set(names) - set(_USER_DATA_MAX_LENGTHS))
    assert not unknown, f"add the longest value of {unknown} to _USER_DATA_MAX_LENGTHS"
    literal = re.sub(r"\$\{[^}!]*\}", "", body).replace("${!", "${")
    worst = len(literal.encode()) + sum(_USER_DATA_MAX_LENGTHS[n] for n in names)
    assert worst <= 16384, f"worst-case user data is {worst} bytes"
