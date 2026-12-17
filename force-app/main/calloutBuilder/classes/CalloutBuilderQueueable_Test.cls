@IsTest
private class CalloutBuilderQueueable_Test {
    @IsTest
    static void testJobKeepsLogAll() {
        CalloutBuilder.logAll = true;
        CalloutBuilder builder =
            new CalloutBuilder('callout:Api').withEndpoint('/items').withMockIfTest(new SuccessMock());
        List<CalloutBuilder> builders = new List<CalloutBuilder>{ builder };
        CalloutCollection callouts = new CalloutCollection(builders);

        Test.startTest();
        CalloutBuilderQueueable.enqueue(callouts);
        CalloutBuilder.logAll = false;
        Test.stopTest();

        Integer logCount = [SELECT COUNT() FROM Callout_Log__c WITH SYSTEM_MODE];
        Assert.areEqual(1, logCount, 'A job should log while logAll was on when it was created');
    }

    private class SuccessMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            return response;
        }
    }
}