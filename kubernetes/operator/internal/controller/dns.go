package controller

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"time"

	"sigs.k8s.io/controller-runtime/pkg/log"

	labsv1alpha1 "github.com/ssahani/conf-computing/operator/api/v1alpha1"
)

var httpClient = &http.Client{Timeout: 10 * time.Second}

type cfDNSRecord struct {
	ID      string `json:"id"`
	Type    string `json:"type"`
	Name    string `json:"name"`
	Content string `json:"content"`
	TTL     int    `json:"ttl"`
	Proxied bool   `json:"proxied"`
}

type cfResponse struct {
	Success bool          `json:"success"`
	Result  []cfDNSRecord `json:"result"`
}

func (r *LabReconciler) createDNSRecords(ctx context.Context, lab *labsv1alpha1.Lab, ports []labsv1alpha1.LabPort) []labsv1alpha1.LabURL {
	logger := log.FromContext(ctx)

	if r.CloudflareToken == "" || r.CloudflareZoneID == "" {
		logger.Info("cloudflare not configured, skipping DNS")
		return nil
	}

	var urls []labsv1alpha1.LabURL
	for _, p := range ports {
		hostname := fmt.Sprintf("%s-%s.%s", lab.Name, p.Name, r.LabDomain)

		record := cfDNSRecord{
			Type:    "A",
			Name:    hostname,
			Content: r.IngressIP,
			TTL:     60,
			Proxied: false,
		}

		body, _ := json.Marshal(record)
		url := fmt.Sprintf("https://api.cloudflare.com/client/v4/zones/%s/dns_records", r.CloudflareZoneID)

		req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
		if err != nil {
			logger.Error(err, "failed to create DNS request", "hostname", hostname)
			continue
		}
		req.Header.Set("Authorization", "Bearer "+r.CloudflareToken)
		req.Header.Set("Content-Type", "application/json")

		resp, err := httpClient.Do(req)
		if err != nil {
			logger.Error(err, "failed to create DNS record", "hostname", hostname)
			continue
		}
		resp.Body.Close()

		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			logger.Info("created DNS record", "hostname", hostname, "ip", r.IngressIP)
			urls = append(urls, labsv1alpha1.LabURL{
				Service: p.Name,
				URL:     fmt.Sprintf("https://%s", hostname),
			})
		} else {
			logger.Info("DNS record creation returned non-success", "hostname", hostname, "status", resp.StatusCode)
		}
	}

	return urls
}

func (r *LabReconciler) deleteDNSRecords(ctx context.Context, lab *labsv1alpha1.Lab, ports []labsv1alpha1.LabPort) {
	logger := log.FromContext(ctx)

	if r.CloudflareToken == "" || r.CloudflareZoneID == "" {
		return
	}

	for _, p := range ports {
		hostname := fmt.Sprintf("%s-%s.%s", lab.Name, p.Name, r.LabDomain)
		baseURL := fmt.Sprintf("https://api.cloudflare.com/client/v4/zones/%s/dns_records", r.CloudflareZoneID)

		// Find the record.
		listURL := fmt.Sprintf("%s?name=%s&type=A", baseURL, hostname)
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, listURL, nil)
		if err != nil {
			continue
		}
		req.Header.Set("Authorization", "Bearer "+r.CloudflareToken)

		resp, err := httpClient.Do(req)
		if err != nil {
			logger.Error(err, "failed to list DNS records", "hostname", hostname)
			continue
		}

		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()

		var cfResp cfResponse
		if err := json.Unmarshal(body, &cfResp); err != nil {
			continue
		}

		// Delete each matching record.
		for _, rec := range cfResp.Result {
			delURL := fmt.Sprintf("%s/%s", baseURL, rec.ID)
			delReq, err := http.NewRequestWithContext(ctx, http.MethodDelete, delURL, nil)
			if err != nil {
				continue
			}
			delReq.Header.Set("Authorization", "Bearer "+r.CloudflareToken)

			delResp, err := httpClient.Do(delReq)
			if err != nil {
				logger.Error(err, "failed to delete DNS record", "hostname", hostname)
				continue
			}
			delResp.Body.Close()
			logger.Info("deleted DNS record", "hostname", hostname)
		}
	}
}
