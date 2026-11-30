package document

import "base:runtime"
import "core:fmt"
import "kadai:yaml"

Markdown_Document :: struct {
	source, path      : string,
	parts             : Frontmatter,
	frontmatter_limits: Frontmatter_Limits,
	root              : yaml.Node,
	status            : Decode_Status,
	boundary_status   : Frontmatter_Status,
	yaml_error        : yaml.Error,
	probe             : yaml.Mapping_Probe,
	diagnostics       : [dynamic]yaml.Diagnostic,
}

@(private)
destroy_markdown :: proc(doc: ^Markdown_Document) {
	for &d in doc.diagnostics do yaml.destroy_diagnostic(&d)
	delete(doc.diagnostics)
	yaml.destroy(&doc.root)
}

@(private)
decode_markdown :: proc(
	doc: ^Markdown_Document,
	marker: string,
	limits: yaml.Limits,
) -> (
	matched: bool,
	err: runtime.Allocator_Error,
) {
	source, path := doc.source, doc.path
	doc.probe = {
		key   = "kadai",
		value = marker,
	}
	if !yaml.valid_limits(limits) {
		doc.status, doc.boundary_status = .Boundary_Error, .Invalid_Limits
		add_diagnostic(doc, yaml.invalid_limits_diagnostic(path, limits)) or_return
		return
	}
	failure: yaml.Diagnostic
	doc.parts, doc.boundary_status = extract_frontmatter(
		source,
		doc.frontmatter_limits,
		&failure,
		path,
	)
	if doc.boundary_status == .Absent do return
	if doc.boundary_status != .Present {
		doc.status = .Boundary_Error
		add_diagnostic(doc, failure) or_return
		return
	}
	header := doc.parts.header
	parse_err: yaml.Parse_Failure
	doc.root, parse_err = yaml.parse_mapping_checked(
		source[header.start:header.end],
		limits,
		&failure,
		path,
		&doc.probe,
	)
	switch e in parse_err {
	case runtime.Allocator_Error:
		return false, e
	case yaml.Error:
		doc.yaml_error = e
		doc.status = .YAML_Error
		failure.location = markdown_location(header, failure.location)
		add_diagnostic(doc, failure) or_return
		return
	}
	discriminator := yaml.lookup(&doc.root, "kadai")
	matched = discriminator != nil && discriminator.kind == .String && discriminator.text == marker
	return
}

@(private)
schema_version :: proc(node: ^yaml.Node) -> (yaml.Integer, bool) {
	if node == nil || node.kind == .Null do return {digits = "1", base = 10}, true
	n, valid := yaml.integer_value(node)
	return n, valid && !n.negative && n.digits != "0"
}

// A broken header is a candidate only with a parser-proven root marker.
// Report the bytes inspected so discovery can enforce aggregate scan budgets.
recognize_candidate :: proc(
	doc: ^Markdown_Document,
	limits: yaml.Limits,
) -> (
	candidate: bool,
	header_bytes: int,
	issue: string,
) {
	header_bytes = doc.parts.header.end - doc.parts.header.start
	if doc.status == .Allocation_Error do return false, header_bytes, "recognition allocation failed"
	if doc.boundary_status == .YAML_Document_Too_Large ||
	   doc.boundary_status == .Task_Source_Too_Large ||
	   doc.boundary_status == .Invalid_Limits ||
	   doc.yaml_error == .Too_Deep ||
	   doc.yaml_error == .Too_Many_Nodes {
		return false, header_bytes, fmt.tprintf("scan incomplete: %s", doc.diagnostics[0].message)
	}
	if doc.status == .Boundary_Error {
		failure: yaml.Parse_Failure
		doc.probe, header_bytes, failure = probe_broken_header(doc.source, doc.probe.value, limits)
		switch e in failure {
		case yaml.Error:
			if e == .Too_Many_Nodes do return false, header_bytes, fmt.tprintf("yaml_nodes_document limit exceeded: observed %d, limit %d", doc.probe.nodes, limits.nodes)
			if e == .Too_Deep do return false, header_bytes, fmt.tprintf("yaml_depth limit exceeded: observed %d, limit %d", limits.depth + 1, limits.depth)
		case runtime.Allocator_Error:
			return false, header_bytes, "recognition allocation failed"
		}
	}
	if doc.status == .Boundary_Error || doc.status == .YAML_Error do return doc.probe.matched, header_bytes, ""
	return doc.status != .Unrecognized, header_bytes, ""
}
