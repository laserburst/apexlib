# CalloutBuilder

## Contents

- [Purpose](#purpose)
- [Structure](#structure)
- [Examples (illustrative)](#examples-illustrative)
  - [Concrete Type](#concrete-type)
  - [Path Parameters](#path-parameters)
  - [Response Body Map With Query Parameters](#response-body-map-with-query-parameters)
  - [Form Bodies](#form-bodies)
  - [XML](#xml)
  - [Sending Files](#sending-files-openai-assistants-api-example)
  - [Guardrails](#guardrails)
  - [Response Sanitizers](#response-sanitizers)
  - [Error Handling](#error-handling)
  - [Callout Logs](#callout-logs)
  - [Mock Overrides](#mock-overrides)

## Purpose

Establishing unified callout approach with basic response handling backed in.

## Structure

1. [CalloutBuilder](classes/CalloutBuilder.cls) - main class. `virtual`, so behavior can be added around a callout by subclassing it — every response variant funnels through `getHttpResponse()`. Under `getResponseBodyMap()`, `getTypedResponseBody()` and `getXmlResponseBody()` it returns the response unsanitized.
2. [CalloutErrorResponse](classes/CalloutErrorResponse.cls) - interface enabling CalloutBuilder to extract error message from any error object.
3. [CalloutRetrier](classes/CalloutRetrier.cls) - interface enabling CalloutBuilder to retry a callout and to change something before the new attempt.
4. [CalloutGuardrail](classes/CalloutGuardrail.cls) - interface for a check that runs before a callout and can block it. Attach implementations with `withGuardrail()` or `withGuardrails()`. [CalloutGuardrailException](classes/CalloutGuardrailException.cls) is the exception a guardrail throws to block.
5. [CalloutResponseSanitizer](classes/CalloutResponseSanitizer.cls) - abstract class for a transformation applied to a validated response before the caller sees it. Attach subclasses with `withResponseSanitizer()` or `withResponseSanitizers()`. [CalloutResponseSanitizerException](classes/CalloutResponseSanitizerException.cls) is the exception a sanitizer throws to block, and [CalloutResponseSanitizerChain](classes/CalloutResponseSanitizerChain.cls) runs several sanitizers as one.
6. [CalloutBuilderQueueable](classes/CalloutBuilderQueueable.cls) - virtual class to run one or many callouts asynchronously, for example, from a trigger.
7. [CalloutCollection](classes/CalloutCollection.cls) - virtual class which is bundling many CalloutBuilder instances, callout preparation and post processing for [CalloutBuilderQueueable](classes/CalloutCollection.cls).
8. [CalloutHexFormBuilder](classes/CalloutHexFormBuilder.cls) - a class to build multipart requests to enable sending files. It's used in `withFile()` method of the CalloutBuilder, and may be used separately. **NOTE:** It's recommended to send files up to 5 Mb: the whole form must fit the callout request size limit, which is 10 Mb in synchronous Apex since Winter '27.
9. [MimeType](classes/MimeType.cls) - a class to resolve popular mime types by file extension. It's used by [CalloutHexFormBuilder](classes/CalloutHexFormBuilder.cls) and can be helpful by itself.
10. [CalloutResponseParser](classes/CalloutResponseParser.cls) - abstract class for reading a response body into a `Map<String, Object>` or an Apex type. [CalloutJsonParser](classes/CalloutJsonParser.cls) and [CalloutXmlParser](classes/CalloutXmlParser.cls) extend it; `CalloutXmlParser` also loads XML into a `Dom.Document`. Pass one to `withResponseParser()`.
11. [CalloutXmlBuilder](classes/CalloutXmlBuilder.cls) - a class to build an XML request body. A class implementing [CalloutXmlSerializable](classes/CalloutXmlSerializable.cls) builds its own element, and `withBody()` takes it as it is.
12. [CalloutLogger](classes/CalloutLogger.cls) - saves a `Callout_Log__c` of each request a logging builder sends or its guardrails block. The module ships the `Callout_Log__c` object, the `Callout_Log_Event__e` platform event, `CalloutLogEventTrigger` and the `Callout_Log_Viewer` permission set. An org's own `Callout_Log__c` collides with it, and Developer and Professional editions allow 5 platform event definitions.
13. [CalloutLogCleanup](classes/CalloutLogCleanup.cls) - a Schedulable that deletes callout logs past their `Retention_End_Date__c`.

## Examples (illustrative)

### Concrete Type

```Java (Apex)
CalloutBuilder cb = new CalloutBuilder(NC)
    .withEndpoint('api/dialog-tokens')
    .withMethod('POST')
    .withHeader('key', 'value')
    .withHeaders(new Map<String, String>{ 'key_2' => 'value_2' })
    .withTimeout(30000)
    .withSuccessType(ExampleResponse.DialogToken.class)
    .withErrorType(ExampleResponse.Error.class)
    .withMockIfTest(new DialogTokenMock())
    .withRetrier(new ExampleRetrier())
    .withMaxRetries(2)
    .withDebugMode(true);

ExampleResponse.DialogToken tokenResponse = (ExampleResponse.DialogToken)cb.getTypedResponseBody();
```

[Full Example](classes/example/ExampleApi.cls)

### Path Parameters

`withPathParameter()` fills a `{name}` placeholder with the value encoded as one path segment; pass it unencoded.

```Java (Apex)
new CalloutBuilder('callout:MyService')
    .withEndpoint('/items/{id}')
    .withPathParameter('id', itemId)
    .getHttpResponse();
```

### Response Body Map With Query Parameters

```Java (Apex)
CalloutBuilder cb = new CalloutBuilder('https://example.com')
    .withEndpoint('/test')
    .withMethod('GET')
    .withHeader('Content-Type', 'application/x-www-form-urlencoded')
    .withQueryParameter('param1', 'value1')
    .withQueryParameters(new Map<String, String>{
        'param2' => 'value2',
        'param3' => 'value3'
    });

Map<String, Object> responseBody = cb.getResponseBodyMap();
```

#### Debug Mode

We can enable debug mode by setting the `debugMode` flag to `true` in the `CalloutBuilder` instance.
It will print the request and response to the debug log including headers and body. Verbose bodies don't print by default.

```Java (Apex)
CalloutBuilder cb = new CalloutBuilder('https://example.com')
    .withEndpoint('/test')
    .withMethod('GET')
    .withDebugMode(true);

Map<String, Object> responseBody = cb.getResponseBodyMap();
```

#### URL Behavior

- For `GET` requests, query parameters _(UTF-8 encoded)_ are appended to the URL: `https://example.com/test?param1=value1&param2=value2&param3=value3`

- For other HTTP methods (e.g., `POST`), parameters are the body when no body is set, and the URL remains: `https://example.com/test`. With a body, they go to the URL as for `GET`.

- When the endpoint already carries a query string, parameters extend it with `&` rather than starting a second one: `withEndpoint('/test?a=1')` + `withQueryParameter('b', '2')` → `https://example.com/test?a=1&b=2`

#### Request Body Note

If you set a body using `.withBody()`, it _will not be overwritten_ by query parameters — whatever the body's type; they go to the URL instead. A `String` body is sent as-is when a non-JSON Content-Type is set.

### Form Bodies

With the Content-Type `application/x-www-form-urlencoded`, `withBody()` sends a Map or an object as form fields, nested in brackets: `items[0][sku]=A1`.

```Java (Apex)
public class NewOrder {
    public List<Item> items = new List<Item>();
}

public class Item {
    public String sku;
    public Integer qty;
}

new CalloutBuilder('callout:MyService')
    .withMethod('POST')
    .withEndpoint('/orders')
    .withHeader('Content-Type', 'application/x-www-form-urlencoded')
    .withBody(newOrder) // one Item: sku 'A1', qty 2
    .getHttpResponse();
```

```properties
# sent as items%5B0%5D%5Bsku%5D=A1&items%5B0%5D%5Bqty%5D=2
items[0][sku]=A1
items[0][qty]=2
```

### XML

`getTypedResponseBody()` reads a response with an XML Content-Type into an Apex type:

```xml
<order id="42">
    <status>open</status>
    <item>A-1</item>
</order>
```

```Java (Apex)
public class OrderResponse {
    public String id;
    public String status;
    public List<String> item = new List<String>();
}

OrderResponse order = (OrderResponse) new CalloutBuilder('callout:OrdersApi')
    .withEndpoint('/orders/{id}')
    .withPathParameter('id', orderId)
    .withSuccessType(OrderResponse.class)
    .getTypedResponseBody();
```

- Initialize the type's List fields, **`public List<String> item = new List<String>();`**, so that a single element becomes a List instead of failing deserialization.
- Even initialized, a List field is `null` when its element is absent.

`getXmlResponseBody()` returns an XML response as a `Dom.Document`. A `Dom.Document` body is sent as XML, and so is a `String` body with an XML Content-Type:

```Java (Apex)
Dom.Document response = new CalloutBuilder('callout:OrdersApi')
    .withEndpoint('/orders')
    .withMethod('POST')
    .withHeader('Content-Type', 'application/xml')
    .withBody('<order><id>' + orderId.escapeXml() + '</id></order>')
    .getXmlResponseBody();
String status = response.getRootElement().getChildElement('status', null).getText();
```

CDATA content is read as the element's text, markup included.

A class implementing `CalloutXmlSerializable` is sent as XML, and its `CalloutXmlBuilder` keeps elements in the order they are added:

```Java (Apex)
public class NewOrder implements CalloutXmlSerializable {
    public String customerId;
    public List<OrderLine> lines = new List<OrderLine>();

    public CalloutXmlBuilder toXmlBuilder() {
        return new CalloutXmlBuilder('order')
            .addValue('customer', this.customerId)
            .addChildren(this.lines);
    }
}

Dom.Document response = new CalloutBuilder('callout:OrdersApi')
    .withEndpoint('/orders')
    .withMethod('POST')
    .withBody(newOrder)
    .getXmlResponseBody();
```

[Full XML Example](classes/example/ExampleXmlApi.cls)

### Sending Files _(OpenAI Assistants API Example)_

Build the multipart form with `CalloutHexFormBuilder`, then pass it to `.withFile()`:

```Java (Apex)
CalloutHexFormBuilder formBuilder = CalloutHexFormBuilder.build()
    .writeParameter('purpose', 'assistants')
    .writeFile('test.txt', file); // file can be Blob or base64 String

HttpResponse response = new CalloutBuilder('callout:OpenAI_NC')
    .withEndpoint('/files')
    .withMethod('POST')
    .withFile(formBuilder)
    .getHttpResponse();
```

#### CalloutHexFormBuilder methods

| Method | Description |
| --- | --- |
| `writeParameter(key, value)` | Plain text form field |
| `writeJsonParameter(key, value)` | JSON form field (`Content-Type: application/json`) |
| `writeJsonParameters(Map<String,String>)` | Bulk JSON form fields |
| `writeFile(fileName, content)` | File part — `content` may be `Blob` or base64 `String` |

---

### Guardrails

`withGuardrail()` attaches one check that runs before the request is sent, `withGuardrails()` a list of them. A guardrail blocks the callout by throwing; returning normally allows it. Repeated calls append, and the chain runs in the order attached.

```Java (Apex)
public with sharing class ProductionOnlyGuardrail implements CalloutGuardrail {
    public void enforce(CalloutBuilder builder) {
        if (builder.getEndpoint().startsWith('/debug')) {
            throw new CalloutGuardrailException('Debug endpoints are not callable.');
        }
    }
}

new CalloutBuilder('callout:MyService')
    .withEndpoint('/v1/resource')
    .withGuardrail(new ProductionOnlyGuardrail())
    .getHttpResponse();
```

A guardrail reads the request through the builder's accessors — `getEndpoint()`, `getMethod()`, `getHeaders()`, `getQueryParameters()`, `getBody()`, `getBodyAsString()`, `constructFullEndpoint()` — and must not execute or change the builder it is inspecting; executing it throws `CalloutBuilderException`.

---

### Response Sanitizers

`withResponseSanitizer()` attaches one transformation applied to the response before the caller sees it, `withResponseSanitizers()` a list of them. A sanitizer extends `CalloutResponseSanitizer` and overrides a `sanitize()` overload for each form it handles: `HttpResponse` for `getHttpResponse()` and `getResponseBodyAsBlob()`, `Map<String, Object>` for `getResponseBodyMap()`, `(Object, System.Type)` for `getTypedResponseBody()`, `Dom.Document` for `getXmlResponseBody()`. An override mutates its argument in place, or blocks the response by throwing; a form not overridden is blocked. Repeated calls append, and the chain runs in the order attached on one shared instance, so the body is parsed once and each sanitizer sees the previous one's output.

```Java (Apex)
public with sharing class RestrictedFolderSanitizer extends CalloutResponseSanitizer {
    public override void sanitize(Map<String, Object> body) {
        body.put('results', this.withoutRestrictedFolders((List<Object>) body.get('results')));
    }
}

new CalloutBuilder('callout:MyService')
    .withEndpoint('/v1/search')
    .withResponseSanitizer(new RestrictedFolderSanitizer())
    .getResponseBodyMap();
```

Sanitizers run after validation, so the retrier, `withDebugMode(true)` and callout logs see the raw response — sanitizing is not log redaction. The `>= 400` error path sees it too, except for a sanitizer that overrides `sanitizeError(HttpResponse)`, which gets the error response first: before the exception is built from it, or, when `withBypassResponseValidation(true)` lets the response through, before the success overloads see it. Throw rather than return quietly on a body the sanitizer cannot handle. A binary response needs `setBodyAsBlob()` in the `HttpResponse` overload, and a sanitizer must not execute the builder it is sanitizing; doing so throws `CalloutBuilderException`.

---

### Error Handling

When the response status is ≥ 400, `CalloutBuilderException` is thrown. The exception carries the HTTP context of the failed response — `code` (status code, e.g. `404`) and `status` (status text, e.g. `'Not Found'`). If `.withErrorType()` is set and the body parses, the deserialized error object is also accessible via `builder.getError()` after the exception is caught:

```Java (Apex)
CalloutBuilder builder = new CalloutBuilder('callout:MyService')
    .withEndpoint('/resource')
    .withErrorType(MyErrorResponse.class);
try {
    builder.getHttpResponse();
} catch (CalloutBuilder.CalloutBuilderException e) {
    if (e.code == 429) {
        // e.g. schedule a later retry instead of failing
    }
    MyErrorResponse err = (MyErrorResponse) builder.getError();
    // err is null when the body is blank or doesn't parse
}
```

Both `code` and `status` are null when the exception is thrown before a callout is made — e.g. a validation error during builder configuration.

---

### Callout Logs

`CalloutBuilder.logAll` saves every request of the transaction and its response as a `Callout_Log__c`, also when the transaction fails. `withLogging()` sets it for one builder.

```Java (Apex)
CalloutBuilder.logAll = true;

new CalloutBuilder('callout:Api')
    .withEndpoint('/items/{id}')
    .withPathParameter('id', itemId)
    .getHttpResponse();

new CalloutBuilder('callout:Auth')
    .withMethod('POST')
    .withEndpoint('/token')
    .withBody(tokenRequest)
    .withLogging(false) // the body holds a client secret
    .getHttpResponse();
```

`CalloutLogCleanup` deletes logs after 90 days, or after the days a builder sets with `withLogRetentionDays()`.

```Java (Apex)
CalloutLogCleanup.scheduleDaily();

new CalloutBuilder('callout:Api')
    .withEndpoint('/payments')
    .withLogging(true)
    .withLogRetentionDays(365) // kept a year for audits
    .getHttpResponse();
```

---

### Mock Overrides

`CalloutBuilder.BUILDER_TO_MOCK_OVERRIDE` lets a test override the mock for a specific endpoint and HTTP method, without touching the production code that creates the builder.

```Java (Apex)
// In a test — override the mock for POST /payments only
CalloutBuilder mockTarget = new CalloutBuilder('callout:PaymentsNC').withEndpoint('/payments').withMethod('POST');
CalloutBuilder.BUILDER_TO_MOCK_OVERRIDE.put(mockTarget, new PaymentErrorMock());

// Any CalloutBuilder targeting the same URL + method picks up PaymentErrorMock,
// even if it has its own .withMockIfTest() set.
```

The override is matched by `constructFullEndpoint()` and `getMethod()`. The override stays installed after its callout, so later callouts to other URLs or methods need a mock of their own.
