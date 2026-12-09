/**
 * @description Deletes Callout_Log__c records on or after their Retention_End_Date__c: Retention_Days__c after
 * creation, 90 days without it. Without sharing: logs are owned by Automated Process.
 * @example
 * CalloutLogCleanup.scheduleDaily();
 * @team Laserburst
 */
public without sharing class CalloutLogCleanup implements Schedulable, Database.Batchable<SObject> {
    private static final String JOB_NAME = 'Callout log cleanup';
    private static final String DAILY_AT_2_AM = '0 0 2 * * ?';

    /**
     * @description scheduleDaily runs the cleanup at 2 AM each day, in the time zone of the user who schedules it.
     * A job already scheduled under its name is kept: job names are unique in the org, tests included
     * @return the CronTrigger Id of the new or the existing job
     */
    public static Id scheduleDaily() {
        List<CronTrigger> jobs = [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME WITH SYSTEM_MODE];
        if (!jobs.isEmpty()) {
            return jobs[0].Id;
        }
        CalloutLogCleanup cleanup = new CalloutLogCleanup();
        return System.schedule(JOB_NAME, DAILY_AT_2_AM, cleanup);
    }

    public void execute(SchedulableContext context) {
        Database.executeBatch(this);
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        return Database.getQueryLocator(
            [SELECT Id FROM Callout_Log__c WHERE Retention_End_Date__c <= TODAY WITH SYSTEM_MODE]
        );
    }

    // a log that fails to delete is deleted on the next run
    public void execute(Database.BatchableContext context, List<Callout_Log__c> logs) {
        Database.delete(logs, false, AccessLevel.SYSTEM_MODE);
    }

    public void finish(Database.BatchableContext context) {
    }
}