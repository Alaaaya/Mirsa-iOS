// Relay events contain metadata only, including when replaying older durable batches.
// Source text and provider candidates remain available through the private operator.
export function translationEventMetadata(batch) {
 return {batch_id:batch.batch_id,entries:batch.entries.map(({queue_id,user_id,bundle_id,revision,version,kind})=>
  ({queue_id,user_id,bundle_id,revision,version,kind}))};
}
