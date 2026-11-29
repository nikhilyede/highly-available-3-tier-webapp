import os
import re
import socket
import hmac
import secrets
from functools import wraps
from pathlib import Path
from datetime import datetime, timezone

import mysql.connector
from dotenv import load_dotenv
from flask import Flask, jsonify, render_template, request, session, redirect, url_for
from werkzeug.security import check_password_hash
from aws_monitoring import get_aws_overview

app = Flask(__name__)
load_dotenv(Path(__file__).resolve().with_name(".env"))
app.config.update(
    SECRET_KEY=os.environ.get("SECRET_KEY") or secrets.token_hex(32),
    SESSION_COOKIE_HTTPONLY=True,
    SESSION_COOKIE_SAMESITE="Lax",
    SESSION_COOKIE_SECURE=os.environ.get("COOKIE_SECURE", "false").lower() == "true",
    PERMANENT_SESSION_LIFETIME=3600,
    MAX_CONTENT_LENGTH=2 * 1024 * 1024,
)
ADMIN_USERNAME = os.environ.get("ADMIN_USERNAME", "")
ADMIN_PASSWORD_HASH = os.environ.get("ADMIN_PASSWORD_HASH", "")
TASK_SERVICES = ("EC2", "S3", "Lambda", "IAM", "VPC", "CloudWatch", "RDS", "CI/CD", "General")
LOGIN_ATTEMPTS = {}


def is_admin():
    return session.get("is_admin") is True


def csrf_token():
    token = session.get("csrf_token")
    if not token:
        token = secrets.token_urlsafe(32)
        session["csrf_token"] = token
    return token


@app.before_request
def protect_mutations():
    if request.method in ("POST", "PUT", "PATCH", "DELETE"):
        if request.endpoint == "login":
            return None
        if is_admin():
            expected = session.get("csrf_token", "")
            supplied = request.headers.get("X-CSRF-Token", "") or request.form.get("csrf_token", "")
            if not expected or not supplied or not hmac.compare_digest(expected, supplied):
                return jsonify({"error": "Invalid or missing CSRF token"}), 403


@app.context_processor
def security_context():
    return {"is_admin": is_admin(), "csrf_token": csrf_token()}


def get_db_connection():
    return mysql.connector.connect(
        host=os.environ["DB_HOST"], port=int(os.environ.get("DB_PORT", 3306)),
        user=os.environ["DB_USER"], password=os.environ["DB_PASSWORD"],
        database=os.environ["DB_NAME"], connection_timeout=5,
    )


def check_database():
    connection = cursor = None
    try:
        connection = get_db_connection()
        cursor = connection.cursor()
        cursor.execute("SELECT 1")
        cursor.fetchone()
        return {"status": "connected", "message": "MySQL connection successful"}
    except (mysql.connector.Error, KeyError, ValueError):
        app.logger.exception("MySQL connection check failed")
        return {"status": "disconnected", "message": "Unable to connect to MySQL"}
    finally:
        if cursor: cursor.close()
        if connection and connection.is_connected(): connection.close()


def public_aws_view(data):
    """Expose useful monitoring data while withholding sensitive identifiers."""
    ec2 = []
    for item in data.get("ec2", []):
        resource_id = item.get("id")
        display_name = item.get("name")
        if not display_name or display_name == resource_id:
            display_name = "Application instance"

        ec2.append({
            "name": display_name,
            "type": item.get("type"),
            "state": item.get("state"),
            "region": item.get("region"),
            "az": item.get("az"),
            "cpu": item.get("cpu"),
            "cpu_history": item.get("cpu_history", []),
        })

    lbs = []
    for item in data.get("load_balancers", []):
        groups = []
        for group in item.get("target_groups", []):
            groups.append({
                "name": group.get("name"),
                "protocol": group.get("protocol"),
                "port": group.get("port"),
                "health": group.get("health", {}),
            })

        lbs.append({
            "name": item.get("name"),
            "type": item.get("type"),
            "state": item.get("state"),
            "dns_name": item.get("dns_name"),
            "scheme": item.get("scheme"),
            "target_health": item.get("target_health", {}),
            "target_groups": groups,
        })

    rds = [{
        "id": "Application database",
        "engine": item.get("engine"),
        "status": item.get("status"),
        "instance_class": item.get("instance_class"),
        "multi_az": item.get("multi_az"),
    } for item in data.get("rds", [])]

    all_alarms = []
    for item in data.get("all_alarms", []):
        alarm = {
            "name": item.get("name"),
            "state": item.get("state"),
            "type": item.get("type"),
            "region": item.get("region"),
            "actions_enabled": item.get("actions_enabled"),
            "updated_at": item.get("updated_at"),
        }
        for key in (
            "namespace", "metric_name", "period", "statistic",
            "threshold", "comparison_operator", "evaluation_periods",
        ):
            if key in item:
                alarm[key] = item[key]
        # Deliberately omit dimensions, ARNs, action targets and raw IDs.
        all_alarms.append(alarm)

    infra = data.get("infrastructure") or {}
    vpc = infra.get("vpc")
    asg = infra.get("autoscaling")
    s3 = infra.get("s3")
    db = infra.get("rds")
    param = infra.get("ssm_parameter")

    safe_infra = {
        "region": infra.get("region"),
        "vpc": ({
            "cidr": vpc.get("cidr"),
            "state": vpc.get("state"),
        } if vpc else None),
        "subnet_count": infra.get("subnet_count", 0),
        "subnets": [{
            "cidr": subnet.get("cidr"),
            "az": subnet.get("az"),
            "available_ips": subnet.get("available_ips"),
            "public": subnet.get("public"),
        } for subnet in infra.get("subnets", [])],
        "internet_gateway": ({
            "state": infra.get("internet_gateway", {}).get("state", "attached")
        } if infra.get("internet_gateway") else None),
        "nat_gateways": [{
            "state": nat.get("state")
        } for nat in infra.get("nat_gateways", [])],
        "autoscaling": ({
            "name": asg.get("name"),
            "min": asg.get("min"),
            "desired": asg.get("desired"),
            "max": asg.get("max"),
            "instances": asg.get("instances"),
            "in_service": asg.get("in_service"),
            "health": asg.get("health"),
        } if asg else None),
        "s3": ({
            "region": s3.get("region"),
            "object_count": s3.get("object_count"),
        } if s3 else None),
        "rds": ({
            "engine": db.get("engine"),
            "version": db.get("version"),
            "status": db.get("status"),
            "class": db.get("class"),
            "multi_az": db.get("multi_az"),
            "storage_encrypted": db.get("storage_encrypted"),
        } if db else None),
        "ssm_parameter": ({
            "type": param.get("type"),
            "available": param.get("available"),
        } if param else None),
        "errors": [],
        "checked_at": infra.get("checked_at"),
    }

    return {
        "region": data.get("region"),
        "summary": {
            key: data.get("summary", {}).get(key)
            for key in (
                "total_instances", "running_instances", "average_cpu",
                "load_balancers", "rds_instances", "active_alarms",
            )
        },
        "ec2": ec2,
        "load_balancers": lbs,
        "rds": rds,
        "alarms": [item for item in all_alarms if item.get("state") == "ALARM"],
        "all_alarms": all_alarms,
        "alarm_summary": data.get("alarm_summary", {}),
        "sns_topics": [{
            "name": item.get("name"),
            "subscription_count": item.get("subscription_count", 0),
            "region": item.get("region"),
        } for item in data.get("sns_topics", [])],
        "available_regions": [
            region for region in data.get("available_regions", [])
            if isinstance(region, str)
            and re.fullmatch(r"[a-z]{2}(?:-[a-z0-9]+)+-\d+", region)
        ],
        "errors": [],
        "infrastructure": safe_infra,
        "timestamp": data.get("timestamp"),
    }


@app.route("/")
def home():
    database = check_database()
    return render_template("index.html", hostname=socket.gethostname(),
        db_status="Connected" if database["status"] == "connected" else "Not Connected",
        db_message=database["message"])


@app.route("/health")
def health():
    return jsonify({"status": "healthy"}), 200


@app.route("/api/status")
def api_status():
    return jsonify({"application": {"status": "running"}, "database": check_database(),
                    "timestamp": datetime.now(timezone.utc).isoformat()}), 200


@app.route("/login", methods=["GET", "POST"])
def login():
    if is_admin(): return redirect(url_for("home"))
    if request.method == "GET": return render_template("login.html", error=None)
    now = datetime.now(timezone.utc).timestamp()
    remote = (request.remote_addr or "unknown")
    attempts = [t for t in LOGIN_ATTEMPTS.get(remote, []) if now - t < 300]
    if len(attempts) >= 8:
        return render_template("login.html", error="Too many attempts. Wait five minutes."), 429
    attempts.append(now)
    LOGIN_ATTEMPTS[remote] = attempts
    username, password = request.form.get("username", ""), request.form.get("password", "")
    configured = bool(os.environ.get("SECRET_KEY") and ADMIN_USERNAME and ADMIN_PASSWORD_HASH)
    valid = configured and hmac.compare_digest(username, ADMIN_USERNAME) and check_password_hash(ADMIN_PASSWORD_HASH, password)
    if not valid:
        return render_template("login.html", error="Invalid credentials or admin login is not configured."), 401
    session.clear()
    session["is_admin"] = True
    session["admin_username"] = ADMIN_USERNAME
    session.permanent = True
    csrf_token()
    LOGIN_ATTEMPTS.pop(remote, None)
    return redirect(url_for("home"))


@app.route("/logout", methods=["POST"])
def logout():
    session.clear()
    return redirect(url_for("home"))


@app.route("/api/auth/status")
def auth_status():
    return jsonify({"authenticated": is_admin(), "username": session.get("admin_username") if is_admin() else None,
                    "csrf_token": csrf_token()}), 200


@app.route("/api/aws/overview")
def aws_overview():
    region = request.args.get("region", "us-east-1")
    if not (region == "all" or re.fullmatch(r"[a-z]{2}(?:-[a-z0-9]+)+-\d+", region)):
        return jsonify({"error": "Invalid AWS region"}), 400
    try:
        force_refresh = request.args.get("refresh") == "1"
        data = get_aws_overview(region=region, force_refresh=force_refresh)
        return jsonify(data if is_admin() else public_aws_view(data)), 200
    except Exception:
        app.logger.exception("AWS monitoring request failed")
        return jsonify({"error": "AWS monitoring is temporarily unavailable"}), 503


@app.route("/tasks")
def tasks_page(): return render_template("tasks.html")


def task_payload(row):
    if not row: return None
    return {"id": row["id"], "title": row["title"], "description": row.get("description") or "",
            "service": row.get("service") or "General", "priority": row["priority"],
            "status": {"pending": "todo", "in_progress": "doing", "completed": "done"}.get(row["status"], "todo"),
            "due_date": row["due_date"].isoformat() if row.get("due_date") else "",
            "created_at": row["created_at"].isoformat() if row.get("created_at") else None,
            "updated_at": row["updated_at"].isoformat() if row.get("updated_at") else None}


@app.route("/api/tasks", methods=["GET", "POST"])
def tasks_api():
    if request.method == "POST" and not is_admin():
        return jsonify({"error": "Admin login required", "login_required": True}), 401
    connection = cursor = None
    if request.method == "GET":
        try:
            connection = get_db_connection(); cursor = connection.cursor(dictionary=True)
            cursor.execute("SELECT id,title,description,service,priority,status,due_date,created_at,updated_at FROM tasks ORDER BY created_at DESC")
            return jsonify([task_payload(row) for row in cursor.fetchall()]), 200
        except mysql.connector.Error:
            app.logger.exception("Unable to fetch tasks"); return jsonify({"error": "Unable to fetch tasks"}), 500
        finally:
            if cursor: cursor.close()
            if connection and connection.is_connected(): connection.close()
    data = request.get_json(silent=True) or {}
    title, description = data.get("title"), data.get("description", "")
    service, priority, status = data.get("service", "General"), data.get("priority", "medium"), data.get("status", "todo")
    due_date = data.get("due_date") or None
    services = ("EC2", "S3", "Lambda", "IAM", "VPC", "CloudWatch", "RDS", "CI/CD", "General")
    if not isinstance(title, str) or not title.strip() or len(title.strip()) > 160: return jsonify({"error": "Title is required (maximum 160 characters)"}), 400
    if not isinstance(description, str) or len(description) > 2000: return jsonify({"error": "Description must be 2,000 characters or fewer"}), 400
    if service not in services or priority not in ("low", "medium", "high") or status not in ("todo", "doing", "done"): return jsonify({"error": "Invalid task fields"}), 400
    if due_date:
        try: datetime.strptime(due_date, "%Y-%m-%d")
        except (TypeError, ValueError): return jsonify({"error": "Due date must use YYYY-MM-DD format"}), 400
    db_status = {"todo": "pending", "doing": "in_progress", "done": "completed"}[status]
    try:
        connection = get_db_connection(); cursor = connection.cursor()
        cursor.execute("INSERT INTO tasks (title,description,service,priority,status,due_date) VALUES (%s,%s,%s,%s,%s,%s)",
                       (title.strip(), description.strip(), service, priority, db_status, due_date))
        new_id = cursor.lastrowid; connection.commit()
        return jsonify({"message": "Task created", "id": new_id}), 201
    except mysql.connector.Error:
        if connection: connection.rollback()
        app.logger.exception("Unable to create task"); return jsonify({"error": "Unable to create task"}), 500
    finally:
        if cursor: cursor.close()
        if connection and connection.is_connected(): connection.close()


@app.route("/api/tasks/<int:task_id>", methods=["GET", "PUT", "DELETE"])
def task_detail(task_id):
    if request.method in ("PUT", "DELETE") and not is_admin():
        return jsonify({"error": "Admin login required", "login_required": True}), 401
    connection = cursor = None
    try:
        connection = get_db_connection(); cursor = connection.cursor(dictionary=True)
        if request.method == "GET":
            cursor.execute("SELECT * FROM tasks WHERE id=%s", (task_id,)); row = cursor.fetchone()
            return (jsonify(task_payload(row)), 200) if row else (jsonify({"error": "Task not found"}), 404)
        if request.method == "DELETE":
            cursor.execute("DELETE FROM tasks WHERE id=%s", (task_id,))
            if cursor.rowcount == 0: return jsonify({"error": "Task not found"}), 404
            connection.commit(); return jsonify({"message": "Task deleted"}), 200
        data = request.get_json(silent=True) or {}
        allowed = {"title", "description", "service", "priority", "status", "due_date"}
        if not data or not set(data).issubset(allowed): return jsonify({"error": "Invalid update fields"}), 400
        cursor.execute("SELECT id FROM tasks WHERE id=%s", (task_id,))
        if not cursor.fetchone(): return jsonify({"error": "Task not found"}), 404
        updates, values = [], []
        if "title" in data:
            v=data["title"]
            if not isinstance(v,str) or not v.strip() or len(v.strip())>160: return jsonify({"error":"Invalid title"}),400
            updates.append("title=%s"); values.append(v.strip())
        if "description" in data:
            v=data["description"]
            if not isinstance(v,str) or len(v)>2000: return jsonify({"error":"Invalid description"}),400
            updates.append("description=%s"); values.append(v.strip())
        if "service" in data:
            if data["service"] not in TASK_SERVICES: return jsonify({"error":"Invalid service"}),400
            updates.append("service=%s"); values.append(data["service"])
        if "priority" in data:
            if data["priority"] not in ("low","medium","high"): return jsonify({"error":"Invalid priority"}),400
            updates.append("priority=%s"); values.append(data["priority"])
        if "status" in data:
            if data["status"] not in ("todo","doing","done"): return jsonify({"error":"Invalid status"}),400
            updates.append("status=%s"); values.append({"todo":"pending","doing":"in_progress","done":"completed"}[data["status"]])
        if "due_date" in data:
            v=data["due_date"] or None
            if v:
                try: datetime.strptime(v,"%Y-%m-%d")
                except (TypeError,ValueError): return jsonify({"error":"Invalid due date"}),400
            updates.append("due_date=%s"); values.append(v)
        if not updates: return jsonify({"error":"No fields to update"}),400
        values.append(task_id); cursor.execute(f"UPDATE tasks SET {', '.join(updates)} WHERE id=%s",tuple(values)); connection.commit()
        return jsonify({"message":"Task updated"}),200
    except mysql.connector.Error:
        if connection: connection.rollback()
        app.logger.exception("Task operation failed"); return jsonify({"error":"Database operation failed"}),500
    finally:
        if cursor: cursor.close()
        if connection and connection.is_connected(): connection.close()


@app.route("/api/tasks/completed", methods=["DELETE"])
def clear_completed():
    if not is_admin(): return jsonify({"error":"Admin login required","login_required":True}),401
    connection = cursor = None
    try:
        connection=get_db_connection(); cursor=connection.cursor()
        cursor.execute("DELETE FROM tasks WHERE status='completed'"); count=cursor.rowcount; connection.commit()
        return jsonify({"message":"Completed tasks cleared","deleted":count}),200
    except mysql.connector.Error:
        if connection: connection.rollback()
        app.logger.exception("Unable to clear completed tasks"); return jsonify({"error":"Unable to clear completed tasks"}),500
    finally:
        if cursor: cursor.close()
        if connection and connection.is_connected(): connection.close()


if __name__ == "__main__": app.run(host="0.0.0.0",port=5000)
