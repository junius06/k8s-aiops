package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	pb "github.com/GoogleCloudPlatform/microservices-demo/src/productcatalogservice/genproto"
)

func TestS3Catalog(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/demo-bucket/items.json" || r.Header.Get("Authorization") == "" {
			t.Errorf("unexpected S3 request %s", r.URL.Path)
		}
		fmt.Fprint(w, `{"products":[{"id":"S3-ITEM"}]}`)
	}))
	defer server.Close()
	t.Setenv("AWS_ENDPOINT_URL_S3", server.URL)
	t.Setenv("AWS_REGION", "ap-northeast-2")
	t.Setenv("AWS_ACCESS_KEY_ID", "test")
	t.Setenv("AWS_SECRET_ACCESS_KEY", "test")
	t.Setenv("CATALOG_S3_BUCKET", "demo-bucket")
	t.Setenv("CATALOG_S3_KEY", "items.json")
	var catalog pb.ListProductsResponse
	if err := loadCatalog(&catalog); err != nil {
		t.Fatal(err)
	}
	if len(catalog.Products) != 1 || catalog.Products[0].Id != "S3-ITEM" {
		t.Fatal("missing S3 item")
	}
}
