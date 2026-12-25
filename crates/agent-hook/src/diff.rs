const CONTEXT_LINES: usize = 3;

#[derive(Clone, Copy, PartialEq, Eq)]
struct DiffLine<'a> {
    text: &'a str,
    has_newline: bool,
}

pub(crate) fn unified_diff(label: &str, before: &str, after: &str) -> String {
    if before == after {
        return String::new();
    }
    let old = split_lines(before);
    let new = split_lines(after);
    let mut prefix = 0;
    while prefix < old.len() && prefix < new.len() && old[prefix] == new[prefix] {
        prefix += 1;
    }
    let mut suffix = 0;
    while suffix < old.len() - prefix
        && suffix < new.len() - prefix
        && old[old.len() - 1 - suffix] == new[new.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let start = prefix.saturating_sub(CONTEXT_LINES);
    let old_changed_end = old.len() - suffix;
    let new_changed_end = new.len() - suffix;
    let old_end = (old_changed_end + CONTEXT_LINES).min(old.len());
    let new_end = (new_changed_end + CONTEXT_LINES).min(new.len());

    let old_count = old_end - start;
    let new_count = new_end - start;
    let old_start = if old_count == 0 { start } else { start + 1 };
    let new_start = if new_count == 0 { start } else { start + 1 };

    let mut output = String::new();
    output.push_str("--- a/");
    output.push_str(label);
    output.push('\n');
    output.push_str("+++ b/");
    output.push_str(label);
    output.push('\n');
    output.push_str(&format!(
        "@@ -{old_start},{old_count} +{new_start},{new_count} @@\n"
    ));
    for line in &old[start..prefix] {
        push_diff_line(&mut output, ' ', *line);
    }
    for line in &old[prefix..old_changed_end] {
        push_diff_line(&mut output, '-', *line);
    }
    for line in &new[prefix..new_changed_end] {
        push_diff_line(&mut output, '+', *line);
    }
    let suffix_context_end = old_end.min(old_changed_end + suffix);
    for line in &old[old_changed_end..suffix_context_end] {
        push_diff_line(&mut output, ' ', *line);
    }
    output
}

fn push_diff_line(output: &mut String, prefix: char, line: DiffLine<'_>) {
    output.push(prefix);
    output.push_str(line.text);
    output.push('\n');
    if !line.has_newline {
        output.push_str("\\ No newline at end of file\n");
    }
}

fn split_lines(contents: &str) -> Vec<DiffLine<'_>> {
    if contents.is_empty() {
        return Vec::new();
    }
    let mut lines = Vec::new();
    for segment in contents.split_inclusive('\n') {
        let has_newline = segment.ends_with('\n');
        let text = if has_newline {
            &segment[..segment.len() - 1]
        } else {
            segment
        };
        lines.push(DiffLine { text, has_newline });
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unified_diff_shows_headers_context_and_both_sides() {
        let before = "{\n  \"hooks\": [\n    {\"third\": true}\n  ]\n}\n";
        let after = "{\n  \"hooks\": [\n    {\"third\": true},\n    {\"openuu\": true}\n  ]\n}\n";
        let rendered = unified_diff("hooks.json", before, after);
        assert!(rendered.starts_with("--- a/hooks.json\n+++ b/hooks.json\n@@ "));
        assert!(rendered.contains("-    {\"third\": true}"));
        assert!(rendered.contains("+    {\"third\": true},"));
        assert!(rendered.contains("+    {\"openuu\": true}"));
        assert!(rendered.ends_with(" }\n"));
    }

    #[test]
    fn identical_content_has_no_diff_and_empty_before_is_supported() {
        assert!(unified_diff("a.json", "{}\n", "{}\n").is_empty());
        let rendered = unified_diff("a.json", "", "{}\n");
        assert!(rendered.contains("@@ -0,0 +1,1 @@\n+{}\n"));
    }

    #[test]
    fn trailing_newline_change_is_visible_in_unified_diff() {
        let rendered = unified_diff("a.json", "{}\n", "{}");
        assert!(rendered.contains("-{}\n+{}\n\\ No newline at end of file\n"));
    }
}
