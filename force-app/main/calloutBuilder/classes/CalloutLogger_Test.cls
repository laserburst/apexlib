@IsTest
private class CalloutLogger_Test {
    @IsTest
    static void testLogValues() {
        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:Api/items?q=a+b&page=2');
        request.setMethod('POST');
        Map<String, String> headers = new Map<String, String>{ 'content-type' => 'application/json' };
        String base64 = 'QUJD'.repeat(250);
        String note = 'lorem ipsum '.repeat(4000);
        String body = '{"name":"kept","file":"' + base64 + '","note":"' + note + '"}';
        CalloutLogger logger = new CalloutLogger(request, headers, body);
        HttpResponse jsonResponse = newResponse('application/json', '{"ok":true}');
        HttpResponse pdfResponse = newResponse('application/pdf', '%PDF-1.4');
        HttpResponse untypedResponse = newResponse('no content type');

        Test.startTest();
        logger.log(jsonResponse);
        logger.log(pdfResponse);
        logger.log(untypedResponse);
        Test.stopTest();

        List<Callout_Log__c> logs = [
            SELECT
                Request_Endpoint__c,
                Request_Query_Parameters__c,
                Request_Content_Type__c,
                Request_Body__c,
                Response_Headers__c,
                Response_Body__c
            FROM Callout_Log__c
            WITH SYSTEM_MODE
            ORDER BY Name
        ];
        String requestBody = logs[0].Request_Body__c;
        String responseHeaders = logs[0].Response_Headers__c;
        Integer bodyLength = requestBody.length();
        String bodyStart = requestBody.left(60);
        Boolean isCookieOmitted = responseHeaders.contains('Set-Cookie: [omitted]');
        Map<String, Object> expected =
            new Map<String, Object>{
                'endpoint' => 'callout:Api/items',
                'query' => 'q=a+b&page=2',
                'contentType' => 'application/json',
                'bodyLength' => 32768,
                'bodyStart' => '{"name":"kept","file":"[base64 omitted]","note":"lorem ipsum',
                'cookieOmitted' => true,
                'responseBodies' => new List<String>{ '{"ok":true}', null, null }
            };
        Map<String, Object> actual =
            new Map<String, Object>{
                'endpoint' => logs[0].Request_Endpoint__c,
                'query' => logs[0].Request_Query_Parameters__c,
                'contentType' => logs[0].Request_Content_Type__c,
                'bodyLength' => bodyLength,
                'bodyStart' => bodyStart,
                'cookieOmitted' => isCookieOmitted,
                'responseBodies' => new List<String>{
                    logs[0].Response_Body__c,
                    logs[1].Response_Body__c,
                    logs[2].Response_Body__c
                }
            };
        Assert.areEqual(expected, actual, 'Values should fit their fields, without base64, binary bodies or secrets');
    }

    @IsTest
    static void testLogNeverThrows() {
        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:Api/items');
        HttpRequest requestWithoutEndpoint = new HttpRequest();
        Map<String, String> headers = new Map<String, String>();
        HttpResponse response = newResponse('application/json', '{}');
        CalloutLogger loggerWithoutEndpoint = new CalloutLogger(requestWithoutEndpoint, headers, '');
        CalloutLogger loggerAtLimit = new CalloutLogger(request, headers, '');
        Integer publishLimit = Limits.getLimitPublishImmediateDML();
        Exception error;

        Test.startTest();
        try {
            loggerWithoutEndpoint.log(response);
            for (Integer i = 0; i < publishLimit; i++) {
                Callout_Log_Event__e filler = new Callout_Log_Event__e();
                EventBus.publishWithAccessLevel(filler, AccessLevel.SYSTEM_MODE);
            }
            loggerAtLimit.log(response);
        } catch (Exception e) {
            error = e;
        }
        Test.stopTest();

        Assert.isNull(error, 'A request without an endpoint and an exhausted publish limit should only skip the log');
    }

    private static HttpResponse newResponse(String body) {
        HttpResponse response = new HttpResponse();
        response.setStatusCode(200);
        response.setHeader('Set-Cookie', 'session=secret');
        response.setBody(body);
        return response;
    }

    private static HttpResponse newResponse(String contentType, String body) {
        HttpResponse response = newResponse(body);
        response.setHeader('Content-Type', contentType);
        return response;
    }
}