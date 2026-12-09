/**
 * @description Saves a Callout_Log__c of each attempt of one CalloutBuilder execution through a Publish Immediately
 * event, which a rollback doesn't undo; logging never throws. Header names are matched ignoring case.
 * @team Laserburst
 */
public with sharing class CalloutLogger {
    private static final String CONTENT_TYPE_HEADER = 'Content-Type';
    private static final String CONTENT_LENGTH_HEADER = 'Content-Length';
    // tokens, not names: a token resolves at compile time, in whatever namespace the class is packaged
    // afmt:ignore
    private static final Map<SObjectField, SObjectField> LOG_FIELDS = new Map<SObjectField, SObjectField>{
        Callout_Log_Event__e.Request_Method__c => Callout_Log__c.Request_Method__c,
        Callout_Log_Event__e.Request_Endpoint__c => Callout_Log__c.Request_Endpoint__c,
        Callout_Log_Event__e.Request_Query_Parameters__c => Callout_Log__c.Request_Query_Parameters__c,
        Callout_Log_Event__e.Request_Content_Type__c => Callout_Log__c.Request_Content_Type__c,
        Callout_Log_Event__e.Request_Body__c => Callout_Log__c.Request_Body__c,
        Callout_Log_Event__e.Response_Status_Code__c => Callout_Log__c.Response_Status_Code__c,
        Callout_Log_Event__e.Response_Status__c => Callout_Log__c.Response_Status__c,
        Callout_Log_Event__e.Response_Headers__c => Callout_Log__c.Response_Headers__c,
        Callout_Log_Event__e.Response_Body__c => Callout_Log__c.Response_Body__c,
        Callout_Log_Event__e.Exception_Message__c => Callout_Log__c.Exception_Message__c,
        Callout_Log_Event__e.Exception_Stack_Trace__c => Callout_Log__c.Exception_Stack_Trace__c,
        Callout_Log_Event__e.Retention_Days__c => Callout_Log__c.Retention_Days__c
    };
    // a match starts only where a run starts, so each character is read about twice: Apex allows 1,000,000 reads
    private static final Pattern BASE64_RUN = Pattern.compile('(?<![A-Za-z0-9+/_-])[A-Za-z0-9+/_-]{256,}={0,2}');
    private static final String BASE64_MARKER = '[base64 omitted]';
    private static final String SECRET_MARKER = '[omitted]';
    private static final Integer BODY_SCAN_LENGTH = 131072;
    // HttpResponse.getBody() copies the whole body to the heap
    private static final Long MAX_READ_RESPONSE_BYTES = 1000000;

    private final HttpRequest request;
    private final String contentType;
    // only the logged form is kept: a String field counts toward the heap
    private final String requestBody;
    private Integer retentionDays;

    /**
     * @param headers the headers set on the builder; HttpRequest.getHeader() is case-sensitive
     * @param body the body as CalloutBuilder sends it, or null for a Blob body;
     * not HttpRequest.getBody(), which copies the whole body to the heap
     */
    public CalloutLogger(HttpRequest request, Map<String, String> headers, String body) {
        this.request = request;
        this.contentType = request.getHeader(CONTENT_TYPE_HEADER) ?? this.getHeader(headers, CONTENT_TYPE_HEADER);
        this.requestBody = this.toLoggedBody(body);
    }

    /**
     * @description withRetentionDays sets Retention_Days__c; CalloutLogCleanup keeps a log without it 90 days
     */
    public CalloutLogger withRetentionDays(Integer retentionDays) {
        this.retentionDays = retentionDays;
        return this;
    }

    /**
     * @description log publishes the request and the response. A response body is kept only with a text
     * Content-Type and a Content-Length of at most 1,000,000 bytes
     */
    public void log(HttpResponse response) {
        try {
            Callout_Log_Event__e event = this.toEvent(response);
            this.publish(event);
        } catch (Exception e) {
            String message = e.getMessage();
            warn('log skipped: ' + message);
        }
    }

    public void log(CalloutException error) {
        try {
            Callout_Log_Event__e event = this.toEvent(error);
            this.publish(event);
        } catch (Exception e) {
            String message = e.getMessage();
            warn('log skipped: ' + message);
        }
    }

    /**
     * @description insertLogs saves published logs as Callout_Log__c records.
     * A log that fails to insert is dropped, not thrown
     */
    public static void insertLogs(List<Callout_Log_Event__e> events) {
        List<Callout_Log__c> logs = new List<Callout_Log__c>();
        for (Callout_Log_Event__e event : events) {
            Callout_Log__c log = toLog(event);
            logs.add(log);
        }
        // user mode is the default from API 67, and the trigger's Automated Process user has no access to the object
        List<Database.SaveResult> results = Database.insert(logs, false, AccessLevel.SYSTEM_MODE);
        for (Database.SaveResult result : results) {
            if (!result.isSuccess()) {
                List<Database.Error> errors = result.getErrors();
                warn('log not saved: ' + errors);
            }
        }
    }

    private Callout_Log_Event__e toRequestEvent() {
        String endpoint = this.request.getEndpoint();
        Callout_Log_Event__e event = new Callout_Log_Event__e();
        event.Request_Method__c = this.request.getMethod();
        event.Request_Endpoint__c = endpoint.substringBefore('?');
        event.Request_Query_Parameters__c = endpoint.substringAfter('?');
        event.Request_Content_Type__c = this.contentType;
        event.Request_Body__c = this.requestBody;
        event.Retention_Days__c = this.retentionDays;
        return event;
    }

    private Callout_Log_Event__e toEvent(HttpResponse response) {
        Map<String, String> headers = this.toHeaderMap(response);
        Callout_Log_Event__e event = this.toRequestEvent();
        event.Response_Status_Code__c = response.getStatusCode();
        event.Response_Status__c = response.getStatus();
        event.Response_Headers__c = this.toLoggedHeaders(headers);
        if (this.hasLoggableBody(headers)) {
            String responseBody = response.getBody();
            event.Response_Body__c = this.toLoggedBody(responseBody);
        }
        return event;
    }

    private Callout_Log_Event__e toEvent(CalloutException error) {
        Callout_Log_Event__e event = this.toRequestEvent();
        event.Exception_Message__c = error.getMessage();
        event.Exception_Stack_Trace__c = error.getStackTraceString();
        return event;
    }

    // CreatedById of a delivered event is the user who published it
    private static Callout_Log__c toLog(Callout_Log_Event__e event) {
        Callout_Log__c log = new Callout_Log__c(User__c = event.CreatedById);
        for (SObjectField eventField : LOG_FIELDS.keySet()) {
            Object value = event.get(eventField);
            SObjectField logField = LOG_FIELDS.get(eventField);
            log.put(logField, value);
        }
        return log;
    }

    // EventBus.publish() runs in user mode from API 67, which needs Create on the event for every caller
    private void publish(Callout_Log_Event__e event) {
        if (this.isAtPublishLimit()) {
            warn('log skipped: Publish Immediately limit reached');
            return;
        }
        this.cutToFieldLengths(event);
        Database.SaveResult result = EventBus.publishWithAccessLevel(event, AccessLevel.SYSTEM_MODE);
        if (!result.isSuccess()) {
            List<Database.Error> errors = result.getErrors();
            warn('log not published: ' + errors);
        }
    }

    // a value longer than its Callout_Log__c field fails the insert
    private void cutToFieldLengths(Callout_Log_Event__e event) {
        for (SObjectField eventField : LOG_FIELDS.keySet()) {
            Object value = event.get(eventField);
            if (value instanceof String) {
                Integer length = LOG_FIELDS.get(eventField).getDescribe().getLength();
                String text = (String) value;
                String cut = text.abbreviate(length);
                event.put(eventField, cut);
            }
        }
    }

    // an exceeded limit throws LimitException, which the caller can't catch
    private Boolean isAtPublishLimit() {
        return Limits.getPublishImmediateDML() >= Limits.getLimitPublishImmediateDML();
    }

    private Boolean hasLoggableBody(Map<String, String> headers) {
        String contentType = this.getHeader(headers, CONTENT_TYPE_HEADER);
        String contentLength = this.getHeader(headers, CONTENT_LENGTH_HEADER);
        return MimeType.isText(contentType) && this.isSmall(contentLength);
    }

    // a response without a numeric Content-Length is read
    private Boolean isSmall(String contentLength) {
        if (contentLength == null || !contentLength.isNumeric()) {
            return true;
        }
        return Long.valueOf(contentLength) <= MAX_READ_RESPONSE_BYTES;
    }

    private Boolean isSecretHeader(String name) {
        String lowerCaseName = name.toLowerCase();
        return lowerCaseName.startsWith('set-cookie')
            || lowerCaseName.contains('token')
            || lowerCaseName.contains('secret')
            || lowerCaseName.contains('auth');
    }

    private Map<String, String> toHeaderMap(HttpResponse response) {
        Map<String, String> headers = new Map<String, String>();
        for (String header : response.getHeaderKeys()) {
            String value = response.getHeader(header);
            headers.put(header, value);
        }
        return headers;
    }

    private String toLoggedHeaders(Map<String, String> headers) {
        List<String> lines = new List<String>();
        for (String name : headers.keySet()) {
            String value = headers.get(name);
            if (this.isSecretHeader(name)) {
                value = SECRET_MARKER;
            }
            lines.add(name + ': ' + value);
        }
        return String.join(lines, '\n');
    }

    // more than BODY_SCAN_LENGTH characters could exceed the regex read limit
    private String toLoggedBody(String body) {
        if (body == null) {
            return null;
        }
        String scanned = body.left(BODY_SCAN_LENGTH);
        Matcher matcher = BASE64_RUN.matcher(scanned);
        return matcher.replaceAll(BASE64_MARKER);
    }

    private String getHeader(Map<String, String> headers, String name) {
        for (String header : headers.keySet()) {
            if (name.equalsIgnoreCase(header)) {
                return headers.get(header);
            }
        }
        return null;
    }

    private static void warn(String message) {
        System.debug(LoggingLevel.WARN, 'CalloutLogger: ' + message);
    }
}