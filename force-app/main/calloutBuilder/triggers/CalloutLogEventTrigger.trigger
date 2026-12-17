trigger CalloutLogEventTrigger on Callout_Log_Event__e(after insert) {
    CalloutLogger.insertLogs(Trigger.new);
}