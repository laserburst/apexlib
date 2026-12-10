@IsTest
private class CalloutLogCleanup_Test {
    @IsTest
    static void testDeletesExpiredLogs() {
        // two days off each boundary: Retention_End_Date__c is a GMT date and TODAY is the user's
        Datetime now = Datetime.now();
        Map<String, Datetime> endpointToCreatedDate =
            new Map<String, Datetime>{
                'default expired' => now.addDays(-92),
                'default kept' => now.addDays(-88),
                'short expired' => now.addDays(-9),
                'long kept' => now.addDays(-120)
            };
        List<Callout_Log__c> logs =
            new List<Callout_Log__c>{
                new Callout_Log__c(Request_Endpoint__c = 'default expired'),
                new Callout_Log__c(Request_Endpoint__c = 'default kept'),
                new Callout_Log__c(Request_Endpoint__c = 'short expired', Retention_Days__c = 7),
                new Callout_Log__c(Request_Endpoint__c = 'long kept', Retention_Days__c = 365)
            };
        Database.insert(logs, AccessLevel.SYSTEM_MODE);
        for (Callout_Log__c log : logs) {
            Datetime createdDate = endpointToCreatedDate.get(log.Request_Endpoint__c);
            Test.setCreatedDate(log.Id, createdDate);
        }
        CalloutLogCleanup cleanup = new CalloutLogCleanup();

        Test.startTest();
        Database.executeBatch(cleanup);
        Test.stopTest();

        List<String> endpoints = new List<String>();
        for (Callout_Log__c log : [SELECT Request_Endpoint__c FROM Callout_Log__c WITH SYSTEM_MODE]) {
            endpoints.add(log.Request_Endpoint__c);
        }
        endpoints.sort();
        Assert.areEqual(
            new List<String>{ 'default kept', 'long kept' },
            endpoints,
            'Logs past Retention_Days__c, or 90 days without it, should be deleted'
        );
    }

    @IsTest
    static void testScheduleDaily() {
        Test.startTest();
        Id jobId = CalloutLogCleanup.scheduleDaily();
        Id secondJobId = CalloutLogCleanup.scheduleDaily();
        Test.stopTest();

        // an org can already hold a job of this name with another cron expression
        CronTrigger job = [SELECT CronJobDetail.Name FROM CronTrigger WHERE Id = :jobId];
        Boolean isSameJob = secondJobId == jobId;
        Assert.areEqual(
            'Callout log cleanup true',
            job.CronJobDetail.Name + ' ' + isSameJob,
            'The cleanup should be scheduled once'
        );
    }
}