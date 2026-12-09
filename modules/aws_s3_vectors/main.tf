# The semantic-search index of the vault (M7 stage 7.5): one S3 Vectors bucket and
# one index for Titan Text Embeddings V2 vectors. A cache, never the source of truth:
# the vault stays in git, and the app rebuilds the index from it (changed notes only).
#
#   vector bucket   jarvis-vault-vectors  (SSE-S3, the default)
#   index           vault-notes           float32, 1024 dimensions, cosine
#
# Vector key = the note's path in the vault. Metadata: "path" (filterable) and
# "excerpt" (not filterable; it is returned with a hit, never searched on).
# 1024 is Titan V2's default output size; changing it means a new index.
# The app keeps an exclude list of private notes and never indexes them (docs/adr/0007).

resource "aws_s3vectors_vector_bucket" "this" {
  vector_bucket_name = var.bucket_name
  force_destroy      = false # a bucket that still holds vectors is not deleted by accident
}

resource "aws_s3vectors_index" "this" {
  vector_bucket_name = aws_s3vectors_vector_bucket.this.vector_bucket_name
  index_name         = var.index_name
  data_type          = "float32"
  dimension          = var.dimension
  distance_metric    = "cosine"

  metadata_configuration {
    non_filterable_metadata_keys = ["excerpt"]
  }
}
