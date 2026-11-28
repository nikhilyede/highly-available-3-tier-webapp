import os
import time
import mysql.connector
from dotenv import load_dotenv
from pathlib import Path

load_dotenv(Path(__file__).resolve().with_name(".env"))

for attempt in range(30):
    try:
        connection = mysql.connector.connect(
            host=os.environ["DB_HOST"],
            port=int(os.getenv("DB_PORT", "3306")),
            user=os.environ["DB_USER"],
            password=os.environ["DB_PASSWORD"],
            database=os.environ["DB_NAME"]
        )

        cursor = connection.cursor()
        cursor.execute("""
            CREATE TABLE IF NOT EXISTS tasks (
                id BIGINT AUTO_INCREMENT PRIMARY KEY,
                title VARCHAR(160) NOT NULL,
                description TEXT,
                service VARCHAR(30) NOT NULL DEFAULT 'General',
                priority ENUM('low','medium','high') DEFAULT 'medium',
                status ENUM('pending','in_progress','completed') DEFAULT 'pending',
                due_date DATE NULL,
                created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
                updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                    ON UPDATE CURRENT_TIMESTAMP
            )
        """)

        connection.commit()
        cursor.close()
        connection.close()
        print("RDS database and tasks table initialized.")
        break

    except Exception as error:
        print(f"Database connection attempt {attempt + 1}/30 failed: {error}")
        if attempt == 29:
            raise
        time.sleep(10)
