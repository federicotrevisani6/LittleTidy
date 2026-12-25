/// "1 item", "1,240 items". The one place that picks singular or plural.
/// `words` is singular; pass `plural` when it is not just an added "s".
func counted(_ count: Int, _ words: String, plural: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? words : plural ?? words + "s")"
}
