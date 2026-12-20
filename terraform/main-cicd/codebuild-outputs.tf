locals {
  artifact_sets = { for k, p in local.codebuilds : k => p.artifacts if can(p.artifacts.artifact1) }
  destinations = {
    for k, a in local.artifact_sets : k => {
      for id, d in a : id => {
        identifier             = try(d.identifier, id)
        type                   = { none = "NO_ARTIFACTS", s3 = "S3", "amazon s3" = "S3", codepipeline = "CODEPIPELINE" }[lower(d.type)]
        location               = try(coalesce(d.bucket_name, ""), null)
        path                   = try(coalesce(d.path, ""), null)
        name                   = try(coalesce(d.object_name, ""), null)
        namespace_type         = upper(try(d.namespace_type, "none"))
        override_artifact_name = try(d.semantic_versioning_enable, false)
        encryption_disabled    = try(d.artifact_encryption_disable, d.artifact_encryotion_disable, false)
        packaging              = try(d.packaging, "ZIP")
      } if startswith(id, "artifact") && try(d.enabled, true)
    }
  }
  caches = { for k, a in local.artifact_sets : k => a.additional_options.cache if can(a.additional_options.cache) }
  build_outputs = {
    for k, d in local.destinations : k => {
      artifacts           = d.artifact1
      secondary_artifacts = { for id, a in d : id => a if id != "artifact1" && a.type == "S3" }
      encryption_key      = try(coalesce(local.artifact_sets[k].additional_options.encryption_key, ""), null)
      cache = {
        type      = { none = "NO_CACHE", s3 = "S3", local = "LOCAL" }[try(local.caches[k].type, "none")]
        location  = try(join("/", compact([local.caches[k].s3.bucket_name, local.caches[k].s3.prefix])), null)
        namespace = try(coalesce(local.caches[k].s3.namespace, ""), null)
        modes = [for mode, on in {
          LOCAL_SOURCE_CACHE       = try(local.caches[k].local.source_cache, false)
          LOCAL_DOCKER_LAYER_CACHE = try(local.caches[k].local.docker_layer_cache, false)
          LOCAL_CUSTOM_CACHE       = try(local.caches[k].local.custom_cache, false)
        } : mode if on]
      }
      logs = {
        cloudwatch          = try(local.codebuilds[k].logs.cloudwatch.enabled, local.codebuilds[k].logs.cloudwatch.enable, true)
        group_name          = try(coalesce(local.codebuilds[k].logs.cloudwatch.group_name, ""), null)
        stream_name         = try(coalesce(local.codebuilds[k].logs.cloudwatch.stream_name_prefix, ""), null)
        s3_location         = try(local.codebuilds[k].logs.s3.enabled, local.codebuilds[k].logs.s3.enable, false) ? join("/", compact([local.codebuilds[k].logs.s3.bucket_name, local.codebuilds[k].logs.s3.prefix])) : null
        encryption_disabled = try(local.codebuilds[k].logs.s3.encryption_disable, false)
      }
    }
  }
}
