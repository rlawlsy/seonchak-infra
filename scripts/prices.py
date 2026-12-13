"""AWS Pricing API로 시드니(ap-southeast-2) 온디맨드 단가를 조회한다.
사용: python -I scripts/prices.py > evidence/cost/prices.json"""
import json
import shutil
import subprocess
import sys

REGION = "ap-southeast-2"


def query(service, filters):
    args = [shutil.which("aws") or "aws.cmd", "pricing", "get-products", "--region", "us-east-1", "--service-code", service,
            "--output", "json", "--filters"]
    for k, v in filters.items():
        args.append(f"Type=TERM_MATCH,Field={k},Value={v}")
    out = subprocess.run(args, capture_output=True, text=True, check=True, shell=False).stdout
    items = [json.loads(p) for p in json.loads(out)["PriceList"]]
    res = []
    for it in items:
        for term in it["terms"].get("OnDemand", {}).values():
            for dim in term["priceDimensions"].values():
                res.append({"desc": dim["description"], "unit": dim["unit"],
                            "usd": float(dim["pricePerUnit"]["USD"])})
    return res


ITEMS = {
    "ec2_t3_small_hr": ("AmazonEC2", {"instanceType": "t3.small", "regionCode": REGION, "operatingSystem": "Linux",
                                      "tenancy": "Shared", "preInstalledSw": "NA", "capacitystatus": "Used"}),
    "rds_t4g_micro_multiaz_hr": ("AmazonRDS", {"instanceType": "db.t4g.micro", "regionCode": REGION,
                                               "databaseEngine": "PostgreSQL", "deploymentOption": "Multi-AZ"}),
    "rds_t4g_micro_single_hr": ("AmazonRDS", {"instanceType": "db.t4g.micro", "regionCode": REGION,
                                              "databaseEngine": "PostgreSQL", "deploymentOption": "Single-AZ"}),
    "rds_gp3_multiaz_gbmo": ("AmazonRDS", {"regionCode": REGION, "volumeType": "General Purpose-GP3",
                                           "deploymentOption": "Multi-AZ", "productFamily": "Database Storage"}),
    "redis_t4g_micro_hr": ("AmazonElastiCache", {"instanceType": "cache.t4g.micro", "regionCode": REGION,
                                                 "cacheEngine": "Redis"}),
    "alb": ("AWSELB", {"regionCode": REGION, "productFamily": "Load Balancer-Application"}),
    "nat": ("AmazonEC2", {"regionCode": REGION, "productFamily": "NAT Gateway"}),
    "ebs_gp3_gbmo": ("AmazonEC2", {"regionCode": REGION, "volumeApiName": "gp3", "productFamily": "Storage"}),
}

result = {}
for key, (svc, flt) in ITEMS.items():
    try:
        result[key] = query(svc, flt)
    except Exception as e:  # noqa: BLE001
        result[key] = f"error: {e}"
json.dump(result, sys.stdout, ensure_ascii=False, indent=1)
