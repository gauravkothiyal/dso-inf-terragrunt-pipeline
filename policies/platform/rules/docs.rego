# Pipeline config as rules see it; read directly (data.pipeline), since walking `data` recurses into the rules.
package platform.rules

import rego.v1

pipeline_doc := p if {
	p := data.pipeline
} else := {}
