import os
import time
import copy
import json
import threading
from datetime import datetime, timedelta, timezone
from concurrent.futures import ThreadPoolExecutor, as_completed

import boto3
from botocore.exceptions import ClientError
from infrastructure_monitoring import get_infrastructure


REGION = os.getenv("AWS_REGION", "us-east-1")

# Shared disk cache: accessible to both Gunicorn workers.
CACHE_TTL = 180
CACHE_DIR = "/tmp/cloudops-dashboard-cache"
_cache_lock = threading.Lock()


def get_aws_session(region=None):
    return boto3.Session(region_name=region or REGION)


def get_enabled_regions():
    """Return AWS regions enabled for this account."""
    session = get_aws_session(REGION)
    response = session.client("ec2").describe_regions(
        AllRegions=False
    )
    return sorted(
        item["RegionName"]
        for item in response.get("Regions", [])
    )


def get_cached(key):
    cache_file = os.path.join(CACHE_DIR, f"{key}.json")

    try:
        with open(cache_file, "r") as file:
            entry = json.load(file)

        if time.time() - entry["time"] < CACHE_TTL:
            return copy.deepcopy(entry["data"])

    except (FileNotFoundError, json.JSONDecodeError, KeyError, OSError):
        pass

    return None


def save_cache(key, data):
    os.makedirs(CACHE_DIR, exist_ok=True)

    cache_file = os.path.join(CACHE_DIR, f"{key}.json")
    temporary_file = f"{cache_file}.{os.getpid()}.tmp"

    entry = {
        "time": time.time(),
        "data": data,
    }

    with _cache_lock:
        try:
            with open(temporary_file, "w") as file:
                json.dump(entry, file)

            os.replace(temporary_file, cache_file)

        finally:
            if os.path.exists(temporary_file):
                os.remove(temporary_file)


def get_ec2_data(session):
    ec2 = session.client("ec2")
    instances = []

    paginator = ec2.get_paginator("describe_instances")

    for page in paginator.paginate():
        for reservation in page["Reservations"]:
            for instance in reservation["Instances"]:
                if instance["State"]["Name"] == "terminated":
                    continue

                tags = {
                    tag["Key"]: tag["Value"]
                    for tag in instance.get("Tags", [])
                }

                instances.append({
                    "id": instance["InstanceId"],
                    "name": tags.get("Name", instance["InstanceId"]),
                    "type": instance["InstanceType"],
                    "state": instance["State"]["Name"],
                    "region": session.region_name or REGION,
                    "az": instance.get("Placement", {}).get("AvailabilityZone"),
                    "private_ip": instance.get("PrivateIpAddress"),
                    "public_ip": instance.get("PublicIpAddress"),
                    "cpu": None,
                    "cpu_history": [],
                })

    # Fetch CPU metrics concurrently.
    running = [
        instance for instance in instances
        if instance["state"] == "running"
    ]

    def fetch_cpu(instance):
        try:
            cloudwatch = session.client("cloudwatch")
            end = datetime.now(timezone.utc)
            start = end - timedelta(hours=1)

            response = cloudwatch.get_metric_statistics(
                Namespace="AWS/EC2",
                MetricName="CPUUtilization",
                Dimensions=[
                    {
                        "Name": "InstanceId",
                        "Value": instance["id"],
                    }
                ],
                StartTime=start,
                EndTime=end,
                Period=300,
                Statistics=["Average"],
            )

            datapoints = response.get("Datapoints", [])

            if datapoints:
                ordered = sorted(datapoints, key=lambda point: point["Timestamp"])
                latest = ordered[-1]
                history = [
                    {
                        "timestamp": point["Timestamp"].astimezone(timezone.utc).isoformat(),
                        "value": round(point["Average"], 2),
                    }
                    for point in ordered
                ]
                return instance["id"], round(latest["Average"], 2), history

        except ClientError:
            pass

        return instance["id"], None, []

    if running:
        with ThreadPoolExecutor(max_workers=8) as executor:
            futures = [
                executor.submit(fetch_cpu, instance)
                for instance in running
            ]

            cpu_results = {
                result[0]: (result[1], result[2])
                for result in (future.result() for future in as_completed(futures))
            }

        for instance in instances:
            cpu, cpu_history = cpu_results.get(instance["id"], (None, []))
            instance["cpu"] = cpu
            instance["cpu_history"] = cpu_history

    return instances


def get_load_balancers(session):
    client = session.client("elbv2")
    response = client.describe_load_balancers()

    results = []

    for lb in response.get("LoadBalancers", []):
        target_groups = []
        totals = {
            "healthy": 0,
            "unhealthy": 0,
            "initial": 0,
            "draining": 0,
            "unused": 0,
        }

        groups_response = client.describe_target_groups(
            LoadBalancerArn=lb["LoadBalancerArn"]
        )

        for group in groups_response.get("TargetGroups", []):
            health_response = client.describe_target_health(
                TargetGroupArn=group["TargetGroupArn"]
            )

            counts = {
                "healthy": 0,
                "unhealthy": 0,
                "initial": 0,
                "draining": 0,
                "unused": 0,
            }

            for target in health_response.get("TargetHealthDescriptions", []):
                state = target["TargetHealth"]["State"]

                if state in counts:
                    counts[state] += 1

            for state, count in counts.items():
                totals[state] += count

            target_groups.append({
                "name": group["TargetGroupName"],
                "protocol": group["Protocol"],
                "port": group["Port"],
                "health": counts,
            })

        results.append({
            "name": lb["LoadBalancerName"],
            "type": lb["Type"],
            "state": lb["State"]["Code"],
            "dns_name": lb["DNSName"],
            "scheme": lb["Scheme"],
            "target_groups": target_groups,
            "target_health": totals,
        })

    return results


def get_rds_instances(session):
    client = session.client("rds")
    response = client.describe_db_instances()

    return [
        {
            "id": db["DBInstanceIdentifier"],
            "engine": db["Engine"],
            "status": db["DBInstanceStatus"],
            "instance_class": db["DBInstanceClass"],
            "multi_az": db["MultiAZ"],
        }
        for db in response.get("DBInstances", [])
    ]


def get_cloudwatch_alarms(session):
    """Retrieve all CloudWatch metric and composite alarms."""
    client = session.client("cloudwatch")
    paginator = client.get_paginator("describe_alarms")

    alarms = []

    for page in paginator.paginate():
        for alarm in page.get("MetricAlarms", []):
            alarms.append({
                "name": alarm["AlarmName"],
                "state": alarm["StateValue"],
                "reason": alarm.get("StateReason", ""),
                "description": alarm.get("AlarmDescription", ""),
                "type": "Metric",
                "region": session.region_name or REGION,
                "actions_enabled": alarm.get("ActionsEnabled", False),
                "updated_at": (
                    alarm["StateUpdatedTimestamp"].isoformat()
                    if alarm.get("StateUpdatedTimestamp") else ""
                ),
                "namespace": alarm.get("Namespace", ""),
                "metric_name": alarm.get("MetricName", ""),
                "dimensions": alarm.get("Dimensions", []),
                "period": alarm.get("Period"),
                "statistic": alarm.get("Statistic", ""),
                "threshold": alarm.get("Threshold"),
                "comparison_operator": alarm.get("ComparisonOperator", ""),
                "evaluation_periods": alarm.get("EvaluationPeriods"),
            })

        for alarm in page.get("CompositeAlarms", []):
            alarms.append({
                "name": alarm["AlarmName"],
                "state": alarm["StateValue"],
                "reason": alarm.get("StateReason", ""),
                "description": alarm.get("AlarmDescription", ""),
                "type": "Composite",
                "region": session.region_name or REGION,
                "actions_enabled": alarm.get("ActionsEnabled", False),
                "updated_at": (
                    alarm["StateUpdatedTimestamp"].isoformat()
                    if alarm.get("StateUpdatedTimestamp") else ""
                ),
            })

    return sorted(
        alarms,
        key=lambda item: (
            item["state"] != "ALARM",
            item["name"].lower(),
        ),
    )



def get_sns_topics(session):
    """Discover SNS topics and subscription counts without exposing endpoints."""
    client = session.client("sns")
    topics = []
    next_token = None

    while True:
        args = {}
        if next_token:
            args["NextToken"] = next_token

        response = client.list_topics(**args)

        for item in response.get("Topics", []):
            arn = item.get("TopicArn", "")
            topic_name = arn.rsplit(":", 1)[-1] if arn else "SNS topic"
            count = 0
            token = None

            while True:
                subscription_args = {"TopicArn": arn}
                if token:
                    subscription_args["NextToken"] = token

                subscriptions = client.list_subscriptions_by_topic(
                    **subscription_args
                )
                count += len(subscriptions.get("Subscriptions", []))
                token = subscriptions.get("NextToken")

                if not token:
                    break

            topics.append({
                "name": topic_name,
                "subscription_count": count,
                "region": session.region_name or REGION,
            })

        next_token = response.get("NextToken")
        if not next_token:
            break

    return sorted(topics, key=lambda item: item["name"].lower())


def summarize_alarms(alarms):
    counts = {
        "ALARM": 0,
        "OK": 0,
        "INSUFFICIENT_DATA": 0,
    }

    for alarm in alarms:
        state = alarm.get("state", "UNKNOWN")
        counts[state] = counts.get(state, 0) + 1

    return counts


def build_summary(ec2, load_balancers, rds, alarms):
    running = [
        instance for instance in ec2
        if instance["state"] == "running"
    ]

    cpu_values = [
        instance["cpu"] for instance in running
        if instance["cpu"] is not None
    ]

    return {
        "total_instances": len(ec2),
        "running_instances": len(running),
        "average_cpu": (
            round(sum(cpu_values) / len(cpu_values), 2)
            if cpu_values else None
        ),
        "load_balancers": len(load_balancers),
        "rds_instances": len(rds),
        "active_alarms": len(alarms),
    }


def fetch_region(region):
    """Fetch independent AWS services concurrently for one region."""
    session = get_aws_session(region)

    services = {
        "ec2": get_ec2_data,
        "load_balancers": get_load_balancers,
        "rds": get_rds_instances,
        "all_alarms": get_cloudwatch_alarms,
        "sns_topics": get_sns_topics,
    }

    data = {}
    errors = []

    with ThreadPoolExecutor(max_workers=5) as executor:
        futures = {
            executor.submit(function, session): name
            for name, function in services.items()
        }

        for future in as_completed(futures):
            name = futures[future]

            try:
                data[name] = future.result()
            except ClientError as error:
                data[name] = []
                errors.append({
                    "service": name,
                    "message": error.response["Error"]["Code"],
                })

    for name in services:
        data.setdefault(name, [])

    data["alarms"] = [
        alarm for alarm in data["all_alarms"]
        if alarm.get("state") == "ALARM"
    ]
    data["alarm_summary"] = summarize_alarms(data["all_alarms"])

    return {
        "region": region,
        "summary": build_summary(
            data["ec2"],
            data["load_balancers"],
            data["rds"],
            data["alarms"],
        ),
        **data,
        "errors": errors,
    }


def get_aws_overview(region=None, force_refresh=False):
    selected_region = region or REGION
    cache_key = selected_region

    if not force_refresh:
        cached = get_cached(cache_key)
        if cached is not None:
            return cached

    if selected_region == "all":
        regions = get_enabled_regions()
        if not regions:
            regions = [REGION]

        # Fetch all regions and infrastructure concurrently.
        with ThreadPoolExecutor(max_workers=4) as executor:
            region_futures = {
                executor.submit(fetch_region, current_region): current_region
                for current_region in regions
            }

            infrastructure_future = executor.submit(
                get_infrastructure,
                get_aws_session(REGION),
            )

            results = {}

            for future in as_completed(region_futures):
                current_region = region_futures[future]
                results[current_region] = future.result()

            infrastructure = infrastructure_future.result()

        ec2 = [
            item for result in results.values()
            for item in result["ec2"]
        ]
        load_balancers = [
            item for result in results.values()
            for item in result["load_balancers"]
        ]
        rds = [
            item for result in results.values()
            for item in result["rds"]
        ]
        alarms = [
            item for result in results.values()
            for item in result["alarms"]
        ]
        all_alarms = [
            item for result in results.values()
            for item in result["all_alarms"]
        ]
        sns_topics = [
            item for result in results.values()
            for item in result["sns_topics"]
        ]
        errors = [
            item for result in results.values()
            for item in result["errors"]
        ]

        data = {
            "region": "all",
            "summary": build_summary(ec2, load_balancers, rds, alarms),
            "ec2": ec2,
            "load_balancers": load_balancers,
            "rds": rds,
            "alarms": alarms,
            "all_alarms": all_alarms,
            "sns_topics": sns_topics,
            "alarm_summary": summarize_alarms(all_alarms),
            "available_regions": regions,
            "errors": errors,
            "infrastructure": infrastructure,
            "timestamp": datetime.now(timezone.utc).isoformat(),
        }

    else:
        # Fetch regional AWS data and project infrastructure concurrently.
        with ThreadPoolExecutor(max_workers=2) as executor:
            regional_future = executor.submit(
                fetch_region,
                selected_region,
            )

            infrastructure_future = executor.submit(
                get_infrastructure,
                get_aws_session(selected_region),
            )

            data = regional_future.result()
            data["infrastructure"] = infrastructure_future.result()
            data["available_regions"] = get_enabled_regions()
            data["timestamp"] = datetime.now(timezone.utc).isoformat()

    save_cache(cache_key, data)
    return data
