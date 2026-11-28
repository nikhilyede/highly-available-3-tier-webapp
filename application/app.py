import os
import re
import socket
from pathlib import Path
from datetime import datetime, timezone

import mysql.connector
from dotenv import load_dotenv
from flask import Flask, jsonify, render_template, request
from aws_monitoring import get_aws_overview

app = Flask(__name__)
load_dotenv(Path(__file__).resolve().with_name(".env"))


def get_db_connection():
    return mysql.connector.connect(
        host=os.environ["DB_HOST"],
        port=int(os.environ.get("DB_PORT", 3306)),
        user=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"],
        database=os.environ["DB_NAME"],
        connection_timeout=5,
    )


def check_database():
    connection = None
    cursor = None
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
        if cursor:
            cursor.close()
        if connection and connection.is_connected():
            connection.close()


@app.route("/")
def home():
    database = check_database()
    return render_template(
        "index.html",
        hostname=socket.gethostname(),
        db_status="Connected" if database["status"] == "connected" else "Not Connected",
        db_message=database["message"],
    )


@app.route("/health")
def health():
    return jsonify({"status": "healthy", "hostname": socket.gethostname()}), 200


@app.route("/api/status")
def api_status():
    return jsonify({
        "application": {"status": "running", "hostname": socket.gethostname()},
        "database": check_database(),
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }), 200


@app.route("/api/aws/overview")
def aws_overview():
    region = request.args.get("region", "us-east-1")

    valid_region = (
        region == "all"
        or re.fullmatch(r"[a-z]{2}(?:-[a-z0-9]+)+-\d+", region)
    )

    if not valid_region:
        return jsonify({"error": "Invalid AWS region"}), 400

    try:
        data = get_aws_overview(region=region)
        return jsonify(data), 200
    except Exception:
        app.logger.exception("AWS monitoring request failed")
        return jsonify({
            "error": "AWS monitoring is temporarily unavailable"
        }), 503


@app.route("/tasks")
def tasks_page():
    return render_template("tasks.html")


def task_payload(row):
    if not row:
        return None
    return {
        "id": row["id"],
        "title": row["title"],
        "description": row.get("description") or "",
        "service": row.get("service") or "General",
        "priority": row["priority"],
        "status": {"pending": "todo", "in_progress": "doing", "completed": "done"}.get(row["status"], "todo"),
        "due_date": row["due_date"].isoformat() if row.get("due_date") else "",
        "created_at": row["created_at"].isoformat() if row.get("created_at") else None,
        "updated_at": row["updated_at"].isoformat() if row.get("updated_at") else None,
    }


@app.route("/api/tasks", methods=["GET", "POST"])
def tasks_api():
    connection = None
    cursor = None

    if request.method == "GET":
        try:
            connection = get_db_connection()
            cursor = connection.cursor(dictionary=True)
            cursor.execute("""
                SELECT id, title, description, service, priority, status,
                       due_date, created_at, updated_at
                FROM tasks ORDER BY created_at DESC
            """)
            return jsonify([task_payload(row) for row in cursor.fetchall()]), 200
        except mysql.connector.Error:
            app.logger.exception("Unable to fetch tasks")
            return jsonify({"error": "Unable to fetch tasks"}), 500
        finally:
            if cursor:
                cursor.close()
            if connection and connection.is_connected():
                connection.close()

    data = request.get_json(silent=True) or {}
    title = data.get("title")
    description = data.get("description", "")
    service = data.get("service", "General")
    priority = data.get("priority", "medium")
    status = data.get("status", "todo")
    due_date = data.get("due_date") or None

    if not isinstance(title, str) or not title.strip() or len(title.strip()) > 160:
        return jsonify({"error": "Title is required (maximum 160 characters)"}), 400
    if not isinstance(description, str) or len(description) > 2000:
        return jsonify({"error": "Description must be 2,000 characters or fewer"}), 400
    if service not in ("EC2", "S3", "Lambda", "IAM", "VPC", "CloudWatch", "RDS", "CI/CD", "General"):
        return jsonify({"error": "Invalid service"}), 400
    if priority not in ("low", "medium", "high"):
        return jsonify({"error": "Invalid priority"}), 400
    if status not in ("todo", "doing", "done"):
        return jsonify({"error": "Invalid status"}), 400
    if due_date:
        try:
            datetime.strptime(due_date, "%Y-%m-%d")
        except (TypeError, ValueError):
            return jsonify({"error": "Due date must use YYYY-MM-DD format"}), 400

    db_status = {"todo": "pending", "doing": "in_progress", "done": "completed"}[status]
    try:
        connection = get_db_connection()
        cursor = connection.cursor()
        cursor.execute("""
            INSERT INTO tasks (title, description, service, priority, status, due_date)
            VALUES (%s, %s, %s, %s, %s, %s)
        """, (title.strip(), description.strip(), service, priority, db_status, due_date))
        new_id = cursor.lastrowid
        connection.commit()
        return jsonify({"message": "Task created", "id": new_id}), 201
    except mysql.connector.Error:
        if connection:
            connection.rollback()
        app.logger.exception("Unable to create task")
        return jsonify({"error": "Unable to create task"}), 500
    finally:
        if cursor:
            cursor.close()
        if connection and connection.is_connected():
            connection.close()


@app.route("/api/tasks/<int:task_id>", methods=["GET", "PUT", "DELETE"])
def task_detail(task_id):
    connection = None
    cursor = None
    try:
        connection = get_db_connection()
        cursor = connection.cursor(dictionary=True)

        if request.method == "GET":
            cursor.execute("SELECT * FROM tasks WHERE id = %s", (task_id,))
            row = cursor.fetchone()
            if not row:
                return jsonify({"error": "Task not found"}), 404
            return jsonify(task_payload(row)), 200

        if request.method == "DELETE":
            cursor.execute("DELETE FROM tasks WHERE id = %s", (task_id,))
            if cursor.rowcount == 0:
                return jsonify({"error": "Task not found"}), 404
            connection.commit()
            return jsonify({"message": "Task deleted"}), 200

        data = request.get_json(silent=True) or {}
        allowed = {"title", "description", "service", "priority", "status", "due_date"}
        if not data or not set(data).issubset(allowed):
            return jsonify({"error": "Invalid update fields"}), 400

        cursor.execute("SELECT id FROM tasks WHERE id = %s", (task_id,))
        if not cursor.fetchone():
            return jsonify({"error": "Task not found"}), 404

        updates, values = [], []
        if "title" in data:
            value = data["title"]
            if not isinstance(value, str) or not value.strip() or len(value.strip()) > 160:
                return jsonify({"error": "Invalid title"}), 400
            updates.append("title = %s"); values.append(value.strip())
        if "description" in data:
            value = data["description"]
            if not isinstance(value, str) or len(value) > 2000:
                return jsonify({"error": "Invalid description"}), 400
            updates.append("description = %s"); values.append(value.strip())
        if "service" in data:
            if data["service"] not in ("EC2", "S3", "Lambda", "IAM", "VPC", "CloudWatch", "RDS", "CI/CD", "General"):
                return jsonify({"error": "Invalid service"}), 400
            updates.append("service = %s"); values.append(data["service"])
        if "priority" in data:
            if data["priority"] not in ("low", "medium", "high"):
                return jsonify({"error": "Invalid priority"}), 400
            updates.append("priority = %s"); values.append(data["priority"])
        if "status" in data:
            if data["status"] not in ("todo", "doing", "done"):
                return jsonify({"error": "Invalid status"}), 400
            updates.append("status = %s")
            values.append({"todo": "pending", "doing": "in_progress", "done": "completed"}[data["status"]])
        if "due_date" in data:
            value = data["due_date"] or None
            if value:
                try:
                    datetime.strptime(value, "%Y-%m-%d")
                except (TypeError, ValueError):
                    return jsonify({"error": "Invalid due date"}), 400
            updates.append("due_date = %s"); values.append(value)

        if not updates:
            return jsonify({"error": "No fields to update"}), 400
        values.append(task_id)
        cursor.execute(f"UPDATE tasks SET {', '.join(updates)} WHERE id = %s", tuple(values))
        connection.commit()
        return jsonify({"message": "Task updated"}), 200

    except mysql.connector.Error:
        if connection:
            connection.rollback()
        app.logger.exception("Task operation failed")
        return jsonify({"error": "Database operation failed"}), 500
    finally:
        if cursor:
            cursor.close()
        if connection and connection.is_connected():
            connection.close()


@app.route("/api/tasks/completed", methods=["DELETE"])
def clear_completed():
    connection = None
    cursor = None
    try:
        connection = get_db_connection()
        cursor = connection.cursor()
        cursor.execute("DELETE FROM tasks WHERE status = 'completed'")
        count = cursor.rowcount
        connection.commit()
        return jsonify({"message": "Completed tasks cleared", "deleted": count}), 200
    except mysql.connector.Error:
        if connection:
            connection.rollback()
        app.logger.exception("Unable to clear completed tasks")
        return jsonify({"error": "Unable to clear completed tasks"}), 500
    finally:
        if cursor:
            cursor.close()
        if connection and connection.is_connected():
            connection.close()


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000)
