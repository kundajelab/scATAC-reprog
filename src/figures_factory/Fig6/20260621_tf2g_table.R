#!/usr/bin/env Rscript
# 20260621_tf2g_table.R
#
# Export TF2G (TF-to-gene) relationships as a long-format table for the paper revision
# (reviewer request: "The TF2G relationships should be provided as a table.").
#
# Companion to PerGeneEnhTF.ipynb (Fig6), which draws the per-gene regulome networks one
# gene at a time. This script produces the underlying data for ALL genes with an E2G link
# and ALL cell states. The per-gene hand-curation in that notebook (cell 29) does not scale,
# so the gene-independent interventions below are baked in instead.
#
# A TF2G edge = a correlated enhancer of a gene overlaps a contribution-score-thresholded
# motif hit of a TF family, in a given cell state. Enhancer "accessibility" in a state is
# operationalized through the per-cluster importance-thresholded motif hits (the per-cluster
# chrombpnet-lite models are trained on each cluster's accessibility), i.e. there is no
# separate peak x cell accessibility matrix.
#
# Output: out/20260621_tf2g_relationships.tsv.gz  (long format, one row per active edge)
#   columns: gene, enhancer_peak, Correlation, FDR, motif_id, TF_family,
#            new_cluster, cell_state_label, n_hits
#
# Run from the Fig6 directory:  Rscript 20260621_tf2g_table.R
# Run with the r4-cran conda env (R 4):
#   /users/surag/anaconda3/envs/r4-cran/bin/Rscript 20260621_tf2g_table.R

suppressMessages({
  library(GenomicRanges)
  library(dplyr)
})

## ---- Inputs ---------------------------------------------------------------

cluster_config <- read.table("../configs/cluster.tsv", comment.char = "", header = TRUE, sep = "\t")
cluster_config$description <- as.character(cluster_config$description)
cluster_config <- cluster_config[!is.na(cluster_config$cluster), ]
rownames(cluster_config) <- as.character(cluster_config$cluster)
N_CLUST <- nrow(cluster_config)

# E2G / peak-gene links, same threshold as the notebook
p2g_links <- read.table("../../analysis/20200925_Peak2Gene/peak2gene_links/RNA_20210725_n59378_ATAC_20210717_n62599/20210826_all_fdr1e-4.tsv",
                        header = TRUE)
p2g_links <- p2g_links[abs(p2g_links$Correlation) > 0.45, ]

# Per-cluster contribution-score-thresholded motif hits
pwm_hits_per_cluster <- list()
for (i in seq(N_CLUST)) {
  bed <- read.table(sprintf("../../analysis/20211007_motif_consolidation/20210820_chrombpnet_lite/importance_thresholded/cluster_idx%d.0.99.bed", i))
  colnames(bed) <- c("chr", "start", "end", "name", "score", "strand", "seq", "imp")
  pwm_hits_per_cluster[[i]] <- GRanges(bed)
}

## ---- Motif family subset (representative id per family; matches notebook) --

# CTCF is kept only for overlap removal and dropped before output. NFIC is excluded.
MOTIF_SUBSET <- c("PO5F1_MOUSE.H11MO.0.A" = "OCTSOX",
                  "SOX15_MA1152.1"        = "SOX",
                  "KLF3_HUMAN.H11MO.0.B"  = "KLF/SP",
                  "CTCF_MA0139.1"         = "CTCF",
                  "AP2A_MOUSE.H11MO.0.A"  = "TFAP2",
                  "FOSL2_HUMAN.H11MO.0.A" = "AP1",
                  "RUNX3_HUMAN.H11MO.0.A" = "RUNX",
                  "TEAD4_HUMAN.H11MO.0.A" = "TEAD",
                  "ZIC3_HUMAN.H11MO.0.B"  = "ZIC")

filt <- list()
for (i in seq(N_CLUST)) {
  filt[[i]] <- pwm_hits_per_cluster[[i]][pwm_hits_per_cluster[[i]]$name %in% names(MOTIF_SUBSET)]
}

## ---- Generic curation: resolve overlapping motif calls (notebook 11-14) ----

# Remove instances of query_motif that overlap any instance of target_motif.
remove_overlapping <- function(gr, query_motif, target_motif) {
  if (!any(gr$name == query_motif) || !any(gr$name == target_motif)) return(gr)
  ov   <- unique(queryHits(findOverlaps(gr, gr[gr$name == target_motif])))
  drop <- ov[as.character(gr$name[ov]) == query_motif]
  if (length(drop)) gr <- gr[-drop]
  gr
}

for (i in seq(N_CLUST)) {
  g <- filt[[i]]
  g <- remove_overlapping(g, "SOX15_MA1152.1",       "PO5F1_MOUSE.H11MO.0.A")  # SOX overlapping OCT-SOX
  g <- remove_overlapping(g, "AP2A_MOUSE.H11MO.0.A", "KLF3_HUMAN.H11MO.0.B")   # TFAP2 overlapping KLF
  g <- remove_overlapping(g, "KLF3_HUMAN.H11MO.0.B", "CTCF_MA0139.1")          # KLF overlapping CTCF
  g <- g[as.character(g$name) != "CTCF_MA0139.1"]                              # drop CTCF
  filt[[i]] <- g
}

## ---- Overlap enhancers with motif hits (inverted: unique peaks once/cluster) ----

uniq_peaks <- unique(as.character(p2g_links$peak))
peaks_gr   <- GRanges(uniq_peaks)

edges <- list()
for (i in seq(N_CLUST)) {
  ov <- findOverlaps(peaks_gr, filt[[i]])
  if (length(ov) == 0) next
  df <- data.frame(peak     = uniq_peaks[queryHits(ov)],
                   motif_id = as.character(filt[[i]]$name[subjectHits(ov)]),
                   stringsAsFactors = FALSE)
  df$TF_family <- as.character(MOTIF_SUBSET[df$motif_id])
  df <- df %>% count(peak, motif_id, TF_family, name = "n_hits")
  df$cluster <- i
  edges[[i]] <- df
}
edges <- bind_rows(edges)

## ---- Manual interventions (gene-independent; internal cluster idx) ---------

# Mapping note: rules were given in new_cluster numbers; translated to internal idx here.
# OS (OCTSOX + SOX) inactive in state 1            -> internal cluster 1
# TFAP2 active only in states 9-14                  -> internal clusters {4,5,6,9,10,14}
# ZIC   active only in states 14,15                 -> internal clusters {6,8}
AP2_ON  <- c(4, 5, 6, 9, 10, 14)
ZIC_ON  <- c(6, 8)

edges <- edges[!(edges$TF_family %in% c("OCTSOX", "SOX") & edges$cluster == 1), ]
edges <- edges[!(edges$TF_family == "TFAP2" & !(edges$cluster %in% AP2_ON)), ]
edges <- edges[!(edges$TF_family == "ZIC"   & !(edges$cluster %in% ZIC_ON)), ]

## ---- Join to genes, label cell states, write -------------------------------

out <- merge(p2g_links[, c("peak", "gene", "Correlation", "FDR")], edges, by = "peak")
out$new_cluster      <- cluster_config[as.character(out$cluster), "new_cluster"]
out$cell_state_label <- cluster_config[as.character(out$cluster), "description"]

out <- out[, c("gene", "peak", "Correlation", "FDR", "motif_id", "TF_family",
               "new_cluster", "cell_state_label", "n_hits")]
colnames(out)[colnames(out) == "peak"] <- "enhancer_peak"
out <- out[order(out$gene, out$enhancer_peak, out$new_cluster, out$TF_family), ]

dir.create("out", showWarnings = FALSE)
out_path <- "out/20260621_tf2g_relationships.tsv.gz"
write.table(out, gzfile(out_path), sep = "\t", quote = FALSE, row.names = FALSE)

cat(sprintf("Wrote %s: %d edges, %d genes, %d enhancers, %d TF families\n",
            out_path, nrow(out), length(unique(out$gene)), length(unique(out$enhancer_peak)),
            length(unique(out$TF_family))))
