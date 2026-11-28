from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

from botocore.exceptions import ClientError


PROJECT = "ha-3tier-webapp"


def get_infrastructure(session):
    region = session.region_name

    result = {
        "region": region,
        "vpc": None,
        "subnet_count": 0,
        "subnets": [],
        "internet_gateway": None,
        "nat_gateways": [],
        "autoscaling": None,
        "s3": None,
        "rds": None,
        "ssm_parameter": None,
        "errors": [],
    }

    def fetch_network():
        data = {
            "vpc": None,
            "subnet_count": 0,
            "subnets": [],
            "internet_gateway": None,
            "nat_gateways": [],
            "errors": [],
        }

        try:
            ec2 = session.client("ec2")
            vpcs = ec2.describe_vpcs(
                Filters=[{"Name": "tag:Name", "Values": [f"{PROJECT}-vpc"]}]
            ).get("Vpcs", [])

            if not vpcs:
                return data

            vpc = vpcs[0]
            vpc_id = vpc["VpcId"]

            data["vpc"] = {
                "id": vpc_id,
                "cidr": vpc["CidrBlock"],
                "state": vpc["State"],
            }

        except ClientError as error:
            data["errors"].append({
                "service": "network",
                "message": error.response["Error"]["Code"],
            })
            return data

        def fetch_subnets():
            try:
                ec2 = session.client("ec2")
                subnets = ec2.describe_subnets(
                    Filters=[{"Name": "vpc-id", "Values": [vpc_id]}]
                ).get("Subnets", [])

                return {
                    "count": len(subnets),
                    "items": [
                        {
                            "id": subnet["SubnetId"],
                            "cidr": subnet["CidrBlock"],
                            "az": subnet["AvailabilityZone"],
                            "available_ips": subnet["AvailableIpAddressCount"],
                            "public": subnet.get("MapPublicIpOnLaunch", False),
                        }
                        for subnet in subnets
                    ],
                }, None
            except ClientError as error:
                return None, {
                    "service": "network_subnets",
                    "message": error.response["Error"]["Code"],
                }

        def fetch_internet_gateway():
            try:
                ec2 = session.client("ec2")
                gateways = ec2.describe_internet_gateways(
                    Filters=[
                        {"Name": "attachment.vpc-id", "Values": [vpc_id]}
                    ]
                ).get("InternetGateways", [])

                gateway = None
                if gateways:
                    gateway = {
                        "id": gateways[0]["InternetGatewayId"],
                        "state": "attached",
                    }

                return gateway, None
            except ClientError as error:
                return None, {
                    "service": "internet_gateway",
                    "message": error.response["Error"]["Code"],
                }

        def fetch_nat_gateways():
            try:
                ec2 = session.client("ec2")
                gateways = ec2.describe_nat_gateways(
                    Filter=[{"Name": "vpc-id", "Values": [vpc_id]}]
                ).get("NatGateways", [])

                return [
                    {
                        "id": nat["NatGatewayId"],
                        "state": nat["State"],
                        "subnet_id": nat["SubnetId"],
                    }
                    for nat in gateways
                ], None
            except ClientError as error:
                return None, {
                    "service": "nat_gateways",
                    "message": error.response["Error"]["Code"],
                }

        # These three lookups are independent after obtaining the VPC ID.
        with ThreadPoolExecutor(max_workers=3) as executor:
            subnet_future = executor.submit(fetch_subnets)
            igw_future = executor.submit(fetch_internet_gateway)
            nat_future = executor.submit(fetch_nat_gateways)

            subnet_data, subnet_error = subnet_future.result()
            igw_data, igw_error = igw_future.result()
            nat_data, nat_error = nat_future.result()

        if subnet_data is not None:
            data["subnet_count"] = subnet_data["count"]
            data["subnets"] = subnet_data["items"]

        if igw_data is not None:
            data["internet_gateway"] = igw_data

        if nat_data is not None:
            data["nat_gateways"] = nat_data

        for error in (subnet_error, igw_error, nat_error):
            if error:
                data["errors"].append(error)

        return data



    def fetch_autoscaling():
        data = {"value": None, "errors": []}
        try:
            client = session.client("autoscaling")
            groups = client.describe_auto_scaling_groups(
                AutoScalingGroupNames=[f"{PROJECT}-asg"]
            ).get("AutoScalingGroups", [])

            if groups:
                group = groups[0]
                instances = group["Instances"]
                data["value"] = {
                    "name": group["AutoScalingGroupName"],
                    "min": group["MinSize"],
                    "desired": group["DesiredCapacity"],
                    "max": group["MaxSize"],
                    "instances": len(instances),
                    "in_service": sum(
                        1 for instance in instances
                        if instance["LifecycleState"] == "InService"
                    ),
                    "health": group["HealthCheckType"],
                }

        except ClientError as error:
            data["errors"].append({
                "service": "autoscaling",
                "message": error.response["Error"]["Code"],
            })
        return data

    def fetch_s3():
        data = {"value": None, "errors": []}
        try:
            sts = session.client("sts")
            s3 = session.client("s3")
            account_id = sts.get_caller_identity()["Account"]
            bucket_name = f"{PROJECT}-{account_id}-{region}"

            location = s3.get_bucket_location(
                Bucket=bucket_name
            ).get("LocationConstraint")

            objects = s3.list_objects_v2(
                Bucket=bucket_name,
                MaxKeys=20,
            ).get("Contents", [])

            data["value"] = {
                "bucket": bucket_name,
                "region": location or "us-east-1",
                "object_count": len(objects),
                "objects": [
                    {
                        "key": obj["Key"],
                        "size_bytes": obj["Size"],
                        "last_modified": obj["LastModified"].isoformat(),
                    }
                    for obj in objects
                ],
            }

        except ClientError as error:
            code = error.response["Error"]["Code"]
            if code not in {"NoSuchBucket", "404", "NotFound"}:
                data["errors"].append({
                    "service": "s3",
                    "message": code,
                })
        return data

    def fetch_rds():
        data = {"value": None, "errors": []}
        try:
            client = session.client("rds")
            databases = client.describe_db_instances(
                DBInstanceIdentifier=f"{PROJECT}-mysql"
            ).get("DBInstances", [])

            if databases:
                db = databases[0]
                data["value"] = {
                    "id": db["DBInstanceIdentifier"],
                    "engine": db["Engine"],
                    "version": db["EngineVersion"],
                    "status": db["DBInstanceStatus"],
                    "class": db["DBInstanceClass"],
                    "endpoint": db.get("Endpoint", {}).get("Address"),
                    "port": db.get("Endpoint", {}).get("Port"),
                    "multi_az": db["MultiAZ"],
                    "storage_encrypted": db["StorageEncrypted"],
                }

        except ClientError as error:
            code = error.response["Error"]["Code"]
            if code != "DBInstanceNotFound":
                data["errors"].append({
                    "service": "rds",
                    "message": code,
                })
        return data

    def fetch_ssm():
        data = {"value": None, "errors": []}
        try:
            client = session.client("ssm")
            parameter = client.get_parameter(
                Name=f"/{PROJECT}/database/password",
                WithDecryption=False,
            )["Parameter"]

            data["value"] = {
                "name": parameter["Name"],
                "type": parameter["Type"],
                "version": parameter["Version"],
                "last_modified": parameter["LastModifiedDate"].isoformat(),
                "available": True,
            }

        except ClientError as error:
            code = error.response["Error"]["Code"]
            if code != "ParameterNotFound":
                data["errors"].append({
                    "service": "ssm",
                    "message": code,
                })
        return data

    # Run independent AWS service checks concurrently.
    with ThreadPoolExecutor(max_workers=5) as executor:
        futures = {
            "network": executor.submit(fetch_network),
            "autoscaling": executor.submit(fetch_autoscaling),
            "s3": executor.submit(fetch_s3),
            "rds": executor.submit(fetch_rds),
            "ssm": executor.submit(fetch_ssm),
        }

        network = futures["network"].result()
        result.update(network)

        for service in ("autoscaling", "s3", "rds", "ssm"):
            data = futures[service].result()
            result[service if service != "autoscaling" else "autoscaling"] = (
                data["value"]
            )
            result["errors"].extend(data["errors"])

        result["errors"].extend(network["errors"])

    # Remove duplicate service/error pairs while preserving their order.
    unique_errors = []
    seen_errors = set()
    for error in result["errors"]:
        key = (error.get("service"), error.get("message"))
        if key not in seen_errors:
            seen_errors.add(key)
            unique_errors.append(error)
    result["errors"] = unique_errors

    result["checked_at"] = datetime.now(timezone.utc).isoformat()
    return result
