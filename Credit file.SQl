-- =============================================================================
-- SCRIPT: Automated Daily Snowflake Warehouse Credit Usage Report
-- =============================================================================
-- This script sets up a complete, automated daily email report for
-- warehouse credit consumption in Snowflake.
--
-- Please review and replace placeholder values before running.
-- =============================================================================

-- STEP 1: Create Notification Integration (Requires ACCOUNTADMIN role)
-- -----------------------------------------------------------------------------
-- This integration allows Snowflake to send emails on your behalf.
-- IMPORTANT: Replace the email addresses in ALLOWED_RECIPIENTS with valid emails.
USE ROLE ACCOUNTADMIN;

CREATE OR REPLACE NOTIFICATION INTEGRATION my_email_integration
    TYPE=EMAIL
    ENABLED=TRUE
    ALLOWED_RECIPIENTS=('your.email@example.com', 'another.admin@example.com');

-- Grant usage of the integration to the SYSADMIN role (or another role of your choice)
-- This role will own the stored procedure and task.
GRANT USAGE ON INTEGRATION my_email_integration TO ROLE SYSADMIN;


-- STEP 2: Create Warehouse, Procedure, and Task (Can be run as SYSADMIN)
-- -----------------------------------------------------------------------------
USE ROLE SYSADMIN;

-- Create a dedicated warehouse for the task to run on.
-- Using a small, separate warehouse for tasks is a best practice.
CREATE OR REPLACE WAREHOUSE task_warehouse
    WAREHOUSE_SIZE = 'XSMALL'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE;

-- Create the stored procedure to generate and email the report.
CREATE OR REPLACE PROCEDURE sp_daily_warehouse_credit_report()
RETURNS STRING
LANGUAGE JAVASCRIPT
EXECUTE AS CALLER
AS
$$
    // Query to get credit usage aggregated by warehouse for the previous day
    var sql_command = `
        SELECT
            warehouse_name,
            SUM(total_elapsed_time) / 1000 AS total_duration_seconds,
            SUM(credits_used_cloud_services) + (SUM(query_load_percent) * (SUM(total_elapsed_time) / (1000 * 60 * 60))) AS total_credits_used
        FROM
            snowflake.account_usage.query_history
        WHERE
            start_time >= DATEADD('day', -1, CURRENT_TIMESTAMP())
            AND start_time < CURRENT_TIMESTAMP()
            AND warehouse_name IS NOT NULL
        GROUP BY
            warehouse_name
        ORDER BY
            total_credits_used DESC;
    `;

    var stmt = snowflake.createStatement({sqlText: sql_command});
    var result_set = stmt.execute();

    // Format the report body
    var report_body = "Daily Warehouse Credit Consumption Report:\n\n";
    report_body += "Warehouse | Duration (s) | Credits Used\n";
    report_body += "--------------------------------------------------\n";

    if (!result_set.next()) {
        report_body += "No warehouse activity in the last 24 hours.";
    } else {
        do {
            var warehouse = result_set.getColumnValue(1);
            var duration = result_set.getColumnValue(2).toFixed(2);
            var credits = result_set.getColumnValue(3).toFixed(4);
            report_body += `${warehouse} | ${duration} | ${credits}\n`;
        } while (result_set.next());
    }

    // Prepare and send the email
    var yesterday = new Date();
    yesterday.setDate(yesterday.getDate() - 1);
    var report_date = yesterday.toISOString().split('T')[0];
    var subject = `Snowflake Warehouse Credit Usage Report for ${report_date}`;

    // IMPORTANT: Replace 'your.email@example.com' with the primary recipient's email.
    // This email must be in the ALLOWED_RECIPIENTS list of your notification integration.
    var mail_sql = `
        CALL SYSTEM$SEND_EMAIL(
            'my_email_integration',
            'your.email@example.com',
            '${subject}',
            '${report_body.replace(/'/g, "''")}'
        );
    `;

    try {
        var mail_stmt = snowflake.createStatement({sqlText: mail_sql});
        mail_stmt.execute();
        return "Warehouse report sent successfully.";
    } catch (err) {
        return "Failed to send email: " + err;
    }
$$;

-- Create the task to run the stored procedure daily.
-- This example runs at 8:00 AM UTC. You can adjust the CRON schedule as needed.
-- Format: 'USING CRON <min> <hour> <day_of_month> <month> <day_of_week> <timezone>'
CREATE OR REPLACE TASK task_send_daily_report
    WAREHOUSE = task_warehouse
    SCHEDULE = 'USING CRON 0 8 * * * UTC'
AS
    CALL sp_daily_warehouse_credit_report();

-- STEP 3: Activate the Task
-- -----------------------------------------------------------------------------
-- Tasks are created in a suspended state by default and must be resumed to run.
ALTER TASK task_send_daily_report RESUME;

-- =============================================================================
-- SETUP COMPLETE
-- =============================================================================
-- To verify, you can check the status of the task:
-- DESC TASK task_send_daily_report;
--
-- To run the report manually for testing:
-- CALL sp_daily_warehouse_credit_report();
-- =============================================================================